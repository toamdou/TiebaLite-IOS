// 楼中楼（旧实现）：数据 TiebaThreadAPI.floor（pbFloor）。
// 视觉结构 = 固定父楼上下文摘要 + 子回复无连线列表；父楼不再占主列表第 0 行，
// 子回复用 TiebaPostRowView 的 reply role（头像列 + body 列 + 楼层徽标）渲染。
// 分页/点赞/父楼图片查看器/顶栏回顶全在原生；媒体互斥沿用 TiebaThreadMediaCoordinator。
import UIKit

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

  /// 父楼作为固定上下文摘要，不参与主列表行排布；子回复才进入 conversation list。
  private let topBackdrop = UIView()
  private let parentHost = UIView()
  private let parentSurface = UIView()
  private let parentRow = TiebaPostRowView()
  private let emptySurface = UIView()
  private let conversationEmptyView = UIContentUnavailableView(configuration: .empty())
  private var parentModel: TiebaPostRowModel?
  private var parentHeightConstraint: NSLayoutConstraint?
  private var parentLeadingConstraint: NSLayoutConstraint?
  private var parentTrailingConstraint: NSLayoutConstraint?
  /// 父楼当前的上移量（= 列表滚动量，钳在 0…父楼高）。见 updateParentHeaderOffset。
  private var lastParentTravel: CGFloat = 0
  private var emptyLeadingConstraint: NSLayoutConstraint?
  private var emptyTrailingConstraint: NSLayoutConstraint?

  /// 父楼摘要与子回复之间的固定 chrome —— 32pt「全部 N 条回复」计数条 + 1px 分界线。
  /// 都挂在固定父楼宿主里：随父楼一起滑走，滑走后子回复直接贴顶。
  private let parentSectionHeader = UIView()
  private let parentSectionLabel = UILabel()
  /// 父楼块与楼中楼列表的分界：1 物理像素发丝线（原 6pt tertiarySystemFill 灰带已去掉）。
  private let parentDivider = UIView()
  /// 父楼块顶部、父楼内容与计数条之间的结构性发丝线：只保留 1 物理像素槽位，
  /// 颜色已随灰色隔断一起去掉（不再用 secondarySystemBackground 做色阶分层）。
  private let parentTopHairline = UIView()
  private let parentSectionHairline = UIView()
  /// E6 父楼展开态：父楼模型会因宽度/主题变化重建，用户点过「展开全文」不该被折回去。
  private var parentContextExpanded = false
  /// 转场（push/pop 动画）或离屏期间收到的主题变化不立刻整表刷新：只记一笔，
  /// 等下一次 viewDidAppear 再落地。刷新会重建行视图与富文本配色，叠在转场帧上就是
  /// 用户看到的「退出楼中楼时闪一下」；转场期间只允许等动画结束后补。
  private var pendingThemeRepublish = false

  /// 父楼块固定 chrome：上留白（topInset，默认 0）+ 32pt 计数条 + 1 物理像素分界线。
  /// 数值全部走设计令牌（Space/字阶），空态栅格也收进这里，避免散落魔法数。
  private enum ParentHeaderMetrics {
    /// 父楼块与导航栏之间不再留灰带：用户反馈「主回复与顶栏被灰色空白隔开」。
    /// 0 让父楼行直接贴在安全区顶（导航栏是玻璃浮层，内容从它下面开始）。
    static let topInset: CGFloat = 0
    static let sectionHeight: CGFloat = 32
    /// 有父楼但无子回复的空态：左右/上 16、底 24（安全区之上）、最小高度 220。
    static let emptyHorizontalInset: CGFloat = TiebaDesignSystem.Space.m
    static let emptyTopInset: CGFloat = TiebaDesignSystem.Space.m
    static let emptyBottomInset: CGFloat = TiebaDesignSystem.Space.l
    static let emptyMinHeight: CGFloat = 220
  }

  /// 1 物理像素发丝线宽度：与行内 hairline 同源，换屏/换缩放比例都不漂移。
  private var parentHairline: CGFloat {
    TiebaPostRowLayout.hairline(view.traitCollection.displayScale)
  }

  /// 父楼块固定 chrome 高度 = topInset 上留白 + 32pt 计数条 + 1 物理像素分界线。
  private var parentChromeHeight: CGFloat {
    ParentHeaderMetrics.topInset + ParentHeaderMetrics.sectionHeight + parentHairline
  }

  /// 骨架首行内白与楼中楼 8pt 节奏同源（基类默认值即 8，这里显式声明来源）。
  override var skeletonInsetTop: CGFloat { TiebaDesignSystem.Space.s }
  /// 浮条停靠位 = 安全区底 + Space.l(24)，与基类默认一致但不再靠魔法数。
  override var pillBottomInset: CGFloat { TiebaDesignSystem.Space.l }

  override var reachEndThreshold: CGFloat { 0.5 }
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
    self.displayFloor = floor.map(String.init) ?? ""
    self.threadAuthorId = threadAuthorId
    self.forumName = forumName
    self.threadTitle = threadTitle
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func installParentContext() {
    // 顶栏/状态栏区域先铺一层不透明页面底色：列表仍可滚到父楼下方，
    // 但绝不会从透明导航栏和父楼卡片上方穿出来。
    topBackdrop.translatesAutoresizingMaskIntoConstraints = false
    topBackdrop.backgroundColor = .systemBackground
    topBackdrop.isUserInteractionEnabled = false
    view.addSubview(topBackdrop)

    parentHost.translatesAutoresizingMaskIntoConstraints = false
    parentHost.isHidden = true
    // 宿主铺不透明页面底（= 扁平列表 pageBackground），父楼行自身也是白底：
    // 顶栏与父楼之间、父楼与子回复之间都不再出现 secondarySystemBackground 灰带。
    parentHost.backgroundColor = .systemBackground
    view.addSubview(parentHost)

    parentSurface.translatesAutoresizingMaskIntoConstraints = false
    // 帖子内部固定扁平：父楼只是固定在顶部的上下文，不做悬浮卡面。
    parentSurface.backgroundColor = .clear
    parentSurface.layer.cornerRadius = 0
    parentSurface.layer.cornerCurve = .continuous
    parentSurface.layer.borderWidth = 0
    parentSurface.layer.borderColor = UIColor.clear.cgColor
    parentSurface.clipsToBounds = false
    parentSurface.layer.shadowOpacity = 0
    parentSurface.layer.shadowPath = nil
    parentHost.addSubview(parentSurface)

    parentRow.translatesAutoresizingMaskIntoConstraints = false
    parentRow.onEvent = { [weak self] event in
      self?.handleParentContextEvent(event)
    }
    // E6：父楼正文默认 5 行（截断与「展开全文」几何由 TiebaPostRowPlan 量），点展开时
    // 原地换成 contextExpanded 模型，不重新请求、不重建列表。
    parentRow.onExpandContext = { [weak self] in
      self?.expandParentContext()
    }
    parentSurface.addSubview(parentRow)

    // 父楼底部 chrome：32pt 计数条（「全部 N 条回复」），直接铺在页面画布上。
    parentSectionHeader.translatesAutoresizingMaskIntoConstraints = false
    parentSectionHeader.backgroundColor = .clear
    parentSectionHeader.isUserInteractionEnabled = false
    parentHost.addSubview(parentSectionHeader)
    parentSectionLabel.translatesAutoresizingMaskIntoConstraints = false
    parentSectionLabel.font = TiebaFont.with(size: TiebaDesignSystem.Typography.meta, weight: .medium)
    parentSectionLabel.textColor = .secondaryLabel
    parentSectionLabel.text = "全部回复"
    parentSectionLabel.accessibilityTraits = .header
    parentSectionHeader.addSubview(parentSectionLabel)
    parentDivider.translatesAutoresizingMaskIntoConstraints = false
    parentDivider.backgroundColor = .separator
    parentDivider.isUserInteractionEnabled = false
    parentHost.addSubview(parentDivider)

    // 父楼不再做「描边」：顶栏与计数条上方只保留 1px 结构槽位（颜色 clear，不画线），
    // 保持与子回复同一 16pt 内容列、不产生水平缩进；底部 1px 由 parentDivider 承担。
    let hairline = TiebaPostRowLayout.hairline(view.traitCollection.displayScale)
    for line in [parentTopHairline, parentSectionHairline] {
      line.translatesAutoresizingMaskIntoConstraints = false
      // 不再画灰色分隔线（用户反馈灰色空白难看）：槽位留着，避免布局链改动。
      line.backgroundColor = .clear
      line.isUserInteractionEnabled = false
      parentHost.addSubview(line)
    }

    let height = parentHost.heightAnchor.constraint(
      equalToConstant: parentChromeHeight
    )
    // 父楼与下面的楼中楼共用同一条内容列：外边距 0，头像由行自己的 16pt 内白给。
    let leading = parentSurface.leadingAnchor.constraint(
      equalTo: parentHost.leadingAnchor,
      constant: 0
    )
    let trailing = parentSurface.trailingAnchor.constraint(
      equalTo: parentHost.trailingAnchor,
      constant: 0
    )
    parentHeightConstraint = height
    parentLeadingConstraint = leading
    parentTrailingConstraint = trailing
    NSLayoutConstraint.activate([
      topBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
      topBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      topBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      topBackdrop.bottomAnchor.constraint(equalTo: parentHost.topAnchor),
      parentHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      parentHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      parentHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      height,
      // 父楼块结构性发丝线槽位：顶部 1px、父楼内容与计数条之间 1px（颜色 clear，不画线）。
      parentTopHairline.topAnchor.constraint(equalTo: parentHost.topAnchor),
      parentTopHairline.leadingAnchor.constraint(equalTo: parentHost.leadingAnchor),
      parentTopHairline.trailingAnchor.constraint(equalTo: parentHost.trailingAnchor),
      parentTopHairline.heightAnchor.constraint(equalToConstant: hairline),
      parentSectionHairline.bottomAnchor.constraint(equalTo: parentSectionHeader.topAnchor),
      parentSectionHairline.leadingAnchor.constraint(equalTo: parentHost.leadingAnchor),
      parentSectionHairline.trailingAnchor.constraint(equalTo: parentHost.trailingAnchor),
      parentSectionHairline.heightAnchor.constraint(equalToConstant: hairline),
      parentSurface.topAnchor.constraint(
        equalTo: parentHost.topAnchor,
        constant: ParentHeaderMetrics.topInset
      ),
      // 高度口径：topInset 上留白 + 行高 + 32pt 计数条 + 1px 分界线，与 applyParentContext 一致。
      // 下链固定串到 host.bottom（父楼行高度由该链反推），不会像旧版那样被 Auto Layout
      // 解析成 0 高把父楼内容整块裁掉。
      parentSurface.bottomAnchor.constraint(equalTo: parentSectionHeader.topAnchor),
      parentSectionHeader.leadingAnchor.constraint(equalTo: parentHost.leadingAnchor),
      parentSectionHeader.trailingAnchor.constraint(equalTo: parentHost.trailingAnchor),
      parentSectionHeader.heightAnchor.constraint(
        equalToConstant: ParentHeaderMetrics.sectionHeight
      ),
      parentSectionLabel.leadingAnchor.constraint(
        equalTo: parentSectionHeader.leadingAnchor,
        constant: TiebaDesignSystem.Space.m
      ),
      parentSectionLabel.trailingAnchor.constraint(
        lessThanOrEqualTo: parentSectionHeader.trailingAnchor,
        constant: -TiebaDesignSystem.Space.m
      ),
      parentSectionLabel.centerYAnchor.constraint(equalTo: parentSectionHeader.centerYAnchor),
      parentDivider.topAnchor.constraint(equalTo: parentSectionHeader.bottomAnchor),
      parentDivider.leadingAnchor.constraint(equalTo: parentHost.leadingAnchor),
      parentDivider.trailingAnchor.constraint(equalTo: parentHost.trailingAnchor),
      parentDivider.heightAnchor.constraint(equalToConstant: hairline),
      parentDivider.bottomAnchor.constraint(equalTo: parentHost.bottomAnchor),
      leading,
      trailing,
      parentRow.leadingAnchor.constraint(equalTo: parentSurface.leadingAnchor),
      parentRow.trailingAnchor.constraint(equalTo: parentSurface.trailingAnchor),
      parentRow.topAnchor.constraint(equalTo: parentSurface.topAnchor),
      parentRow.bottomAnchor.constraint(equalTo: parentSurface.bottomAnchor),
    ])

    emptySurface.translatesAutoresizingMaskIntoConstraints = false
    // 空态直接读在白底上；宿主保留用于布局，不再画一整块灰/白大容器。
    emptySurface.backgroundColor = .clear
    emptySurface.layer.cornerRadius = 0
    emptySurface.layer.cornerCurve = .continuous
    emptySurface.layer.borderWidth = 0
    emptySurface.layer.borderColor = UIColor.clear.cgColor
    emptySurface.clipsToBounds = false
    emptySurface.isHidden = true
    view.addSubview(emptySurface)

    conversationEmptyView.configuration = makeEmptyConfiguration()
    conversationEmptyView.backgroundColor = .clear
    conversationEmptyView.translatesAutoresizingMaskIntoConstraints = false
    emptySurface.addSubview(conversationEmptyView)

    let emptyLeading = emptySurface.leadingAnchor.constraint(
      equalTo: view.leadingAnchor,
      constant: ParentHeaderMetrics.emptyHorizontalInset
    )
    let emptyTrailing = emptySurface.trailingAnchor.constraint(
      equalTo: view.trailingAnchor,
      constant: -ParentHeaderMetrics.emptyHorizontalInset
    )
    emptyLeadingConstraint = emptyLeading
    emptyTrailingConstraint = emptyTrailing
    let emptyBottom = emptySurface.bottomAnchor.constraint(
      equalTo: view.safeAreaLayoutGuide.bottomAnchor,
      constant: -ParentHeaderMetrics.emptyBottomInset
    )
    emptyBottom.priority = .defaultHigh
    let emptyMinHeight = emptySurface.heightAnchor.constraint(
      greaterThanOrEqualToConstant: ParentHeaderMetrics.emptyMinHeight
    )
    emptyMinHeight.priority = .defaultHigh
    NSLayoutConstraint.activate([
      emptySurface.topAnchor.constraint(
        equalTo: parentHost.bottomAnchor,
        constant: ParentHeaderMetrics.emptyTopInset
      ),
      emptyLeading,
      emptyTrailing,
      emptyBottom,
      emptyMinHeight,
      conversationEmptyView.leadingAnchor.constraint(equalTo: emptySurface.leadingAnchor),
      conversationEmptyView.trailingAnchor.constraint(equalTo: emptySurface.trailingAnchor),
      conversationEmptyView.topAnchor.constraint(equalTo: emptySurface.topAnchor),
      conversationEmptyView.bottomAnchor.constraint(equalTo: emptySurface.bottomAnchor),
    ])
    // 状态栏那块底色必须压在最上：父楼会随滚动上移，不挡住它就会从
    // 半透明导航栏下面穿出来。
    view.bringSubviewToFront(topBackdrop)
    // 固定父楼/空态/浮条都是阅读层；toast 必须始终在最上。
    view.bringSubviewToFront(pill)
  }

  /// 父楼摘要落地：`nil` = 没有父楼（藏宿主并把高度压到只剩固定 chrome）。
  ///
  /// 高度 = topInset(上留白) + 父楼行高 + 32(「全部 N 条回复」计数条) + 1px(分界线)，与
  /// `installParentContext` 里的约束一一对应；只改约束常量、不重建视图，所以
  /// 点赞/主题切换/展开全文都不会重绑父楼行。
  private func applyParentContext(model: TiebaPostRowModel?) {
    parentModel = model
    guard let model else {
      parentHost.isHidden = true
      parentHeightConstraint?.constant = parentChromeHeight
      return
    }
    parentHost.isHidden = false
    parentRow.apply(model: model)
    // E6 32pt 吸顶计数条：条数优先取服务端的楼中楼总数，首包未回时退回已加载条数。
    let total = model.post.subPostNum > 0 ? model.post.subPostNum : subPosts.count
    parentSectionLabel.text = total > 0 ? "全部 \(total) 条回复" : "全部回复"
    parentHeightConstraint?.constant = model.measuredHeight + parentChromeHeight
    // 高度变了要按新高度重新钳一次上移量：点赞/换字号/展开全文会让父楼长高，
    // 此时如果已经滚走，直接 isHidden=false 会把父楼"弹"回屏幕。
    applyParentHeaderOffset()
  }

  /// E6：父楼正文默认 5 行（Plan 负责截断），点「展开全文」原地展开 ——
  /// 不重新请求、不重建列表，只把父楼模型换成 `contextExpanded` 版本并重算固定上下文高度。
  private func expandParentContext() {
    guard let model = parentModel, model.contextExpanded == false else { return }
    parentContextExpanded = true
    let expanded = model.expandedContext()
    parentModel = expanded
    parentRow.apply(model: expanded)
    parentHeightConstraint?.constant = expanded.measuredHeight + parentChromeHeight
    applyParentHeaderOffset()
    // 列表顶部让位的高度必须跟着长高：不重算 contentInset，子回复会被展开的父楼盖住。
    applyInsets()
    view.setNeedsLayout()
  }

  /// 按 lastParentTravel 落一次父楼位移与显隐（高度变化后也要重算）。
  private func applyParentHeaderOffset() {
    guard parentModel != nil else { return }
    let height = parentHeightConstraint?.constant ?? 0
    guard height > 0 else { return }
    let travel = min(lastParentTravel, height)
    parentHost.transform = CGAffineTransform(translationX: 0, y: -travel)
    // 完全滑出后藏起来：列表回弹时父楼不该在内容上再露一条边。
    parentHost.isHidden = travel >= height - 0.5
  }

  /// 有父楼但没有楼中楼：父楼摘要继续钉在顶部，只有 conversation 区换空态。
  /// 不走 `showState(.empty)`——那是整页空态，会把父楼一起藏掉。
  private func showEmptyConversation() {
    stateView.isHidden = true
    skeletonView.isHidden = true
    list.isHidden = true
    emptySurface.isHidden = false
    applyChromeVisibility()
  }

  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  /// 转场动画中或视图已离屏时只挂起，等 `viewDidAppear` 再整表刷新：转场帧里改背景色 /
  /// 重建行视图会闪一下（退出楼中楼的观感问题），而离屏时刷新本来也没人看。
  func screenThemeDidChange() {
    guard view.window != nil, transitionCoordinator == nil else {
      pendingThemeRepublish = true
      return
    }
    applyPaletteAndRepublish()
  }

  /// 主题落地：重刷自绘色 + 重建父楼/子回复模型（父楼在 list 之外，只换 label 颜色不够）。
  private func applyPaletteAndRepublish() {
    applyPalette()
    parentModel = nil
    // 宽度闸门与"宽度未就位就暂存"都归 driver，这里只判"已经发布过一页"。
    if pageKey.isEmpty == false {
      publish(fresh: false)
    }
  }

  /// 转场期间积压的主题刷新在动画结束后补一次（只补最后状态，不排队）。
  private func flushPendingThemeRepublishIfNeeded() {
    guard pendingThemeRepublish else { return }
    pendingThemeRepublish = false
    applyPaletteAndRepublish()
  }

  override func applyPalette() {
    super.applyPalette()
    // 页面画布 = 扁平列表的 pageBackground（= .systemBackground），父楼宿主铺同一张
    // 不透明底、计数条 clear：不再用 secondarySystemBackground / tertiarySystemFill 做色阶分层。
    view.backgroundColor = .systemBackground
    list.backgroundColor = .clear
    parentHost.backgroundColor = .systemBackground
    parentSectionHeader.backgroundColor = .clear
    parentSectionLabel.textColor = .secondaryLabel
    parentDivider.backgroundColor = .separator
    parentSurface.backgroundColor = .clear
    parentSurface.layer.cornerRadius = 0
    parentSurface.layer.borderWidth = 0
    parentSurface.layer.borderColor = UIColor.clear.cgColor
    parentSurface.layer.shadowOpacity = 0
    parentSurface.layer.shadowPath = nil
    emptySurface.backgroundColor = .clear
    emptySurface.layer.borderColor = UIColor.clear.cgColor
    // 空态刷新键是配置值，主题切换后要重建配置才会换 tint。
    conversationEmptyView.configuration = makeEmptyConfiguration()
  }

  /// 空态配置（含跟随主题 tint 的刷新键）：装配与换主题两处共用，色值不漂移。
  private func makeEmptyConfiguration() -> UIContentUnavailableConfiguration {
    var empty = UIContentUnavailableConfiguration.empty()
    empty.image = UIImage(systemName: "bubble.left.and.bubble.right")
    empty.text = "还没有楼中楼"
    empty.secondaryText = "成为第一个加入这场对话的人"
    var retry = UIButton.Configuration.filled()
    retry.title = "刷新"
    // E6：空态刷新键跟随主题 tint，不再写死 #0A6CFF（夜间/琥珀主题下会突兀）。
    retry.baseBackgroundColor = TiebaChromeTheme.current.tint
    retry.baseForegroundColor = .white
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
    applyPalette()
    installSharedSubviews()
    installParentContext()
    configureSharedList()
    // conversation 行自带克制 hairline；关闭 list 的卡片档行距缝隙，避免双分隔。
    list.separatorHeight = 0
    list.onScroll = { [weak self] scrollView in
      self?.updateParentHeaderOffset(scrollView)
    }
    reload()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 转场期间挂起的主题刷新在这里落地：此时 push/pop 动画已结束，刷新不会闪转场帧。
    flushPendingThemeRepublishIfNeeded()
  }

  /// 列表自带 refreshControl 且 contentInsetAdjustmentBehavior = .never：顶部内白自补。
  override func applyInsets() {
    applyBaseInsets()
    let contextHeight = parentModel == nil ? 0 : (parentHeightConstraint?.constant ?? 0)
    // 顶部让出父楼那一块（父楼随后会随滚动一起滑走，见 updateParentHeaderOffset）。
    list.contentInsetTop = view.safeAreaInsets.top + contextHeight
    list.contentInsetBottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    // 父楼与列表同一内容列：不再额外收 12pt（收窄会让父楼比下面的楼中楼窄一圈、
    // 头像/正文整体右偏 12pt —— 用户报的"严重右偏"就是这个）。
    let inset = list.horizontalInset
    parentLeadingConstraint?.constant = inset
    parentTrailingConstraint?.constant = -inset
    emptyLeadingConstraint?.constant = inset
    emptyTrailingConstraint?.constant = -inset
  }

  /// 顶部父楼随列表一起滚走。
  ///
  /// 父楼仍是"列表之外的固定视图"（不进行排布，分页/命中索引都不用动），
  /// 但每帧按滚动量整体上移，位移与内容顶严格同步 —— 观感与"父楼是列表第一行"
  /// 完全一致：用户要求它滑出屏幕，而不是常显。
  private func updateParentHeaderOffset(_ scrollView: UIScrollView) {
    guard parentModel != nil else { return }
    let height = parentHeightConstraint?.constant ?? 0
    guard height > 0 else { return }
    let travel = min(max(scrollView.contentOffset.y + scrollView.contentInset.top, 0), height)
    guard abs(travel - lastParentTravel) > 0.5 else { return }
    lastParentTravel = travel
    applyParentHeaderOffset()
  }

  // MARK: - 数据

  override func reload() {
    guard !isLoading else {
      list.endRefreshing()
      return
    }
    guard !threadId.isEmpty, !postId.isEmpty else {
      list.endRefreshing()
      showState(.error("缺少帖子或楼层 ID"))
      return
    }
    isLoading = true
    loadGeneration += 1
    let generation = loadGeneration
    if rowPosts.isEmpty {
      emptySurface.isHidden = true
      showState(.loading)
    }
    Task { @MainActor in
      defer {
        self.isLoading = false
        self.isUserRefresh = false
        self.list.endRefreshing()
      }
      do {
        let page = try await TiebaThreadAPI.floor(
          threadId: self.threadId,
          postId: self.postId,
          forumId: self.forumId,
          page: 1
        )
        self.apply(page, replacing: true, generation: generation)
        if generation == self.loadGeneration, self.isUserRefresh {
          TiebaSceneHaptics.fire("toggle")
        }
      } catch {
        guard generation == self.loadGeneration else { return }
        if self.rowPosts.isEmpty, self.parentModel == nil {
          self.emptySurface.isHidden = true
          self.showState(.error(error.localizedDescription))
        } else {
          if self.rowPosts.isEmpty {
            self.showEmptyConversation()
          }
          self.pill.showResult(success: false, text: "加载失败")
        }
      }
    }
  }

  override func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, currentPage > 0 else { return }
    isLoadingMore = true
    list.footerState = .loading
    let generation = loadGeneration
    Task { @MainActor in
      defer {
        self.isLoadingMore = false
        // 代际不符 = 期间已整页替换：footer 交给新代际的 apply。
        if generation == self.loadGeneration {
          self.list.footerState = self.hasMore ? .more : .none
        }
      }
      do {
        let page = try await TiebaThreadAPI.floor(
          threadId: self.threadId,
          postId: self.postId,
          forumId: self.forumId,
          page: self.currentPage + 1
        )
        guard generation == self.loadGeneration else { return }
        self.apply(page, replacing: false, generation: generation)
      } catch {
        guard generation == self.loadGeneration else { return }
        self.pill.showResult(success: false, text: "加载失败")
      }
    }
  }

  private func apply(_ page: TiebaThreadFloorPage, replacing: Bool, generation: Int) {
    guard generation == loadGeneration else { return }
    if replacing {
      floorPost = page.floorPost
      subPosts = page.subPosts
      if displayFloor.isEmpty, let floor = page.floorPost?.floor, floor > 0 {
        displayFloor = String(floor)
        if let host = parent as? TiebaRouteHostViewController { host.syncNativeScreenChrome() }
      }
    } else {
      // 服务端每页会回吐楼层本体：仅在本页缺父楼时补上（按 id 去重回复）。
      if floorPost == nil { floorPost = page.floorPost }
      let existing = Set(subPosts.map(\.id))
      subPosts.append(contentsOf: page.subPosts.filter { existing.contains($0.id) == false })
    }
    currentPage = page.current
    hasMore = page.hasMore
    // 父楼是钉住的：没有父楼才走整页空态；有父楼但没有楼中楼时用固定上下文 +
    // conversation 空态，父楼摘要不能消失。
    if floorPost == nil, subPosts.isEmpty {
      emptySurface.isHidden = true
      parentHost.isHidden = true
      showState(.empty)
      return
    }
    emptySurface.isHidden = true
    list.footerState = subPosts.isEmpty ? .none : (hasMore ? .more : .none)
    // 只有整页替换才换页键；loadMore 同页键追加，避免重绑可见子回复。
    publish(fresh: replacing)
  }

  /// 外观/字号/网格开关变化后重推之前：父楼模型单独挂在列表之外，它的重建判据
  /// 只有宽度与帖子 id，看不见这些偏好 —— 不清掉就会拿旧几何顶回去。
  override func discardReuseMemoForAppearance() {
    parentModel = nil
  }

  override var driverKeyPrefix: String { "subposts-\(threadId)-\(postId)" }

  /// 后台测量结果盒：prepare 在 detached 上写、land 在主线程读，同一 Task 内顺序 await。
  private final class PreparedSubpostsPage: @unchecked Sendable {
    var models: [TiebaPostRowModel] = []
    var posts: [TiebaThreadPost] = []
    var parent: TiebaPostRowModel?
    var identities: [TiebaRowDiff.Entry.Identity] = []
  }

  /// 行模型构建：父楼模型单独挂在固定上下文宿主上，主列表只承载子回复。
  ///
  /// 页键 / 宽度闸门 / 发布序号 / 回主守卫归 `TiebaRowPageDriver.publishPrepared`。
  override func publish(fresh: Bool) {
    let source = subPosts
    // 纯追加判据同帖子页：新行以已发布行为前缀（只比 id）⇒ 不换页键 ⇒ 不整页 reload。
    let previousIds = rowPosts.map(\.id)
    let appendOnly =
      !previousIds.isEmpty
      && source.count >= previousIds.count
      && zip(source, previousIds).allSatisfy { $0.id == $1 }
    let parentPost = floorPost
    let authorId = threadAuthorId
    let forum = forumName
    let preferences = TiebaPostPreferences.load()
    let blockFilter = TiebaPostBlockFilter.load()
    let palette = list.palette.base
    let accountUid = TiebaBackgroundSnapshot.shared.uid
    let hideBlocked = TiebaPreferenceSnapshot.bool("hideBlockedContent", default: false)
    let shouldStickToTop = list.isHidden || list.isAtTop
    let existingParent = parentModel
    // E6：父楼展开态是用户选择，跨「宽度/主题重建」保留（重建判据只看 id/宽度）。
    let contextExpanded = parentContextExpanded
    let box = PreparedSubpostsPage()
    driver.publishPrepared(fresh: fresh, appendOnly: appendOnly) { key, width in
      let parentKey = "\(key)-parent"
      // 父楼模型的重建判据依赖宽度，宽度由驱动传进来。
      let rebuildParent =
        parentPost == nil
        || existingParent == nil
        || (existingParent?.containerWidth == width) == false
        || (existingParent?.post.id == parentPost?.id) == false
      var models: [TiebaPostRowModel] = []
      var kept: [TiebaThreadPost] = []
      var identities: [TiebaRowDiff.Entry.Identity] = []
      for post in source {
        if hideBlocked {
          if blockFilter.isUserBlocked(uid: post.authorId, name: post.authorName) { continue }
          if blockFilter.isContentBlocked(post.plainText) { continue }
        }
        models.append(TiebaPostRowModel(
          pageKey: key,
          index: models.count,
          post: post,
          isMain: false,
          canDelete: accountUid.isEmpty == false && post.authorId == accountUid,
          threadAuthorId: authorId,
          toolbar: nil,
          preferences: preferences,
          blockFilter: blockFilter,
          palette: palette,
          forumName: forum,
          containerWidth: width,
          // E6：子回复走 compactReply ⇒ 头像 30pt、内容列缩进 56pt，与父楼 36pt/64pt 分层。
          compactReply: true
        ))
        kept.append(post)
        identities.append(TiebaPostRowIdentity.make(post))
      }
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
      box.models = models
      box.posts = kept
      box.parent = parent
      box.identities = identities
    } land: { [weak self] key in
      guard let self else { return }
      self.rowPosts = box.posts
      self.applyParentContext(model: box.parent)
      TiebaPostRowMetrics.shared.prepare(pageKey: key, models: box.models)
      if box.models.isEmpty {
        self.showEmptyConversation()
      } else {
        TiebaKindRowPages.shared.publish(
          pageKey: key,
          kinds: Array(repeating: .post, count: box.models.count)
        )
        self.list.setPage(pageKey: key, identities: box.identities)
        self.showList()
      }
      self.applyInsets()
      if shouldStickToTop {
        self.list.scrollToTop(animated: false)
      }
      self.view.setNeedsLayout()
      self.refreshMediaVisibility()
    }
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
    TiebaSceneHaptics.fire("press")
    TiebaClipboard.setString(post.plainText.isEmpty ? "[图片/视频/音频]" : post.plainText)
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
    guard let visibleIndex = rowPosts.firstIndex(where: { $0.id == postId }),
      let current = TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: visibleIndex),
      let updated = subPosts.first(where: { $0.id == postId })
    else { return }
    let key = pageKey
    Task { @MainActor in
      let model = await Task.detached(priority: .userInitiated) {
        TiebaPostRowModel(replacing: current, post: updated)
      }.value
      guard self.pageKey == key else { return }
      if self.rowPosts.indices.contains(visibleIndex) {
        self.rowPosts[visibleIndex] = updated
      }
      TiebaPostRowMetrics.shared.replace(pageKey: key, index: visibleIndex, model: model)
      self.list.setPage(
        pageKey: key,
        identities: self.rowPosts.map { TiebaPostRowIdentity.make($0) }
      )
    }
  }

  private func republishParentRow() {
    guard let current = parentModel, let updated = floorPost else { return }
    let key = pageKey
    Task { @MainActor in
      let model = await Task.detached(priority: .userInitiated) {
        TiebaPostRowModel(replacing: current, post: updated)
      }.value
      guard self.pageKey == key, self.floorPost?.id == updated.id else { return }
      self.applyParentContext(model: model)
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
    guard requireLogin(), runOnce("agree:\(post.id)") else { return }
    let next = post.isAgree == false
    patchPost(post.id) {
      $0.isAgree = next
      $0.agreeNum = max(0, $0.agreeNum + (next ? 1 : -1))
    }
    refreshRow(postId: post.id)
    Task { @MainActor in
      defer { finishOnce("agree:\(post.id)") }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId,
          postId: post.id,
          agree: next,
          objType: objType
        )
        TiebaSceneHaptics.fire("action-success")
        pill.showResult(success: true, text: next ? "点赞成功" : "已取消点赞")
      } catch {
        if let current = self.currentPost(id: post.id), current.isAgree == next {
          self.patchPost(post.id) {
            $0.isAgree = next == false
            $0.agreeNum = max(0, $0.agreeNum + (next ? -1 : 1))
          }
          self.refreshRow(postId: post.id)
        }
        TiebaSceneHaptics.fire("action-fail")
        pill.showResult(success: false, text: "点赞失败，请稍后重试")
      }
    }
  }

  private func patchPost(_ postId: String, _ patch: (inout TiebaThreadPost) -> Void) {
    if let index = subPosts.firstIndex(where: { $0.id == postId }) {
      patch(&subPosts[index])
    } else if var parent = floorPost, parent.id == postId {
      patch(&parent)
      floorPost = parent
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
    if forum.isEmpty == false { lines.append("\(forum)吧") }
    lines.append(url)
    TiebaShareSheet.present(text: lines.joined(separator: "\n"), from: presenterViewController)
  }

  private func threadURL(postId: String) -> String {
    postId.isEmpty
      ? "https://tieba.baidu.com/p/\(threadId)"
      : "https://tieba.baidu.com/p/\(threadId)?pid=\(postId)"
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
    let items = model.images.compactMap {
      TiebaPhotoItem(image: $0, preferences: model.preferences)
    }
    guard items.isEmpty == false else { return }
    let contextTitle = threadTitle.isEmpty ? Self.floorSummary(post) : threadTitle
    let source: TiebaPhotoBrowser.SourceFrameProvider = { [weak self] pageIndex in
      guard let self, let local = self.parentRow.imageRect(at: pageIndex) else { return nil }
      return self.parentRow.convert(local, to: nil)
    }
    TiebaPhotoBrowser.present(
      items: items,
      initialIndex: index,
      transition: TiebaPhotoTransition(frame: rect, contextTitle: contextTitle),
      sourceFrameProvider: source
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
