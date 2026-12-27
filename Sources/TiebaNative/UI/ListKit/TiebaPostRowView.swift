// 帖子行视图（thread/[id] 的 hero + conversation 回复，以及楼中楼固定父卡）与其内嵌媒体。
//
// 同一个视图按 plan.role 呈现三种阅读语义：hero 编辑式主贴、context 固定上下文摘要、
// reply 头像列 + body 列 + 线程竖线。行高仍由 TiebaPostRowMetrics 预先算好，
// 本视图只按 model.plan 摆 frame（测多少画多少），不在滚动中做实时布局/材质。
// 交互自管（点赞/菜单/头像/楼中楼/图片），只把语义动作经 onEvent 外传；
// 视频/语音的互斥与离屏暂停由 TiebaThreadMediaCoordinator 收敛（原 mediaBusStore）。
import AVFoundation
import AVKit
import UIKit
import Nuke
import NukeExtensions

/// Forum/Thread 阅读面共用的无障碍色与 surface token。
enum TiebaAccessibleColors {
  static let surfaceRadius: CGFloat = TiebaDesignSystem.Radius.card

  static let metadata = TiebaChromeTheme.default.metadataLabel

  static let icon: UIColor = metadata

  /// 楼中楼预览的内嵌面：只比页面高一层，不画边、不画线。
  static var nestedSurface: UIColor { TiebaChromeTheme.current.nestedSurface }

  static var elevatedSurface: UIColor { TiebaChromeTheme.current.elevatedSurface }
}

// MARK: - 帖子卡视图
final class TiebaPostRowView: UIView {
  var onEvent: ((TiebaPostRowEvent) -> Void)?

  /// 上一次真正贴上去的模型（身份比较）：同一个实例重复 apply 直接返回（见 apply(model:)）。
  weak var appliedModel: TiebaPostRowModel?

  /// 上一次贴进正文 TextNode 的 attributed（身份比较，见 loadEmoticonsIfNeeded）。
  var assignedText: NSAttributedString?

  let cardView = UIView()
  var avatarView: TiebaForumAvatarView?
  /// 主帖作者信息区与头像共用个人主页入口。
  let heroMetaControl = TiebaPostHitControl(frame: .zero)
  let titleLabel = UILabel()
  let nameLabel = UILabel()
  let metaLabel = UILabel()
  let levelLabel = UILabel()
  let lzLabel = UILabel()
  let floorLabel = UILabel()
  let hotLabel = UILabel()
  let likeIcon = UIImageView()
  let likeLabel = UILabel()
  let menuButton = UIButton(type: .system)
  // F-B 投票卡：浅底圆角容器 + 题目 + 选项行 + 底部元信息。选项行是自绘控件
  //（底色进度 + 文本 + 占比），帧由 plan 给，子帧 = plan 绝对帧 - 卡片原点。
  let pollCardView = UIView()
  let pollTitleLabel = UILabel()
  let pollMetaLabel = UILabel()
  let pollSubmit = UIButton(type: .system)
  var pollOptionViews: [TiebaPollOptionControl] = []
  let avatarControl = TiebaPostHitControl(frame: .zero)
  let likeControl = UIControl()
  // [显示] 正文 = TextNode 渲染（移植自上游 Display/Source/TextNode.swift 的排版/绘制路径）：
  // 行高/行距/截断/配色全部由 plan 的行距因子 + TextNode 排版决定，逐项与系统排版对拍（见 27 号文档）。
  // 选择、链接按压高亮、无障碍元素都读**同一份 cachedLayout** —— 几何与绘制同源，没有第二套排版。
  struct ParagraphViews {
    let node: TiebaImmediateTextNode
    let selection: TiebaTextSelectionNode
    let links: UIView
  }
  var paragraphViews: [ParagraphViews] = []
  let textNode = TiebaImmediateTextNode()
  /// 选择层（长按选词 / 拖手柄改选 / 编辑菜单）：叠在正文之上，命中与否由它自己的 hitTest 决定。
  var textSelectionNode: TiebaTextSelectionNode?
  /// 链接按压高亮（跨行连续）：正文之上、选择层之下。
  let linkHighlightNode = TiebaLinkHighlightingNode(color: .clear)
  /// 链接的无障碍元素容器（与正文同框的透明层；正文本体仍由 textNode 自己作为元素）。
  let textAccessibilityOverlay = UIView()
  /// 按下中的链接（抬手时据此决定打开；移开手指即取消）。
  var pressedLink: (url: String, displayText: String)?
  /// 链接按压识别器（delegate 判据要用到它：只按在链接上才成立）。
  var linkPressRecognizer: UILongPressGestureRecognizer?
  var selectionMenu: UIMenu?
  var selectionMenuInteraction: UIEditMenuInteraction?
  /// 主贴标题的长按菜单（标题是 UILabel，不走正文的 TextNode 选择层，单独挂一套）。
  var titleMenu: UIMenu?
  var titleMenuInteraction: UIEditMenuInteraction?
  /// 空白处菜单避开正文、媒体和操作控件。
  var rowBlankMenu: UIMenu?
  var rowBlankMenuInteraction: UIEditMenuInteraction?
  var rowBlankPressRecognizer: UILongPressGestureRecognizer?
  let blockedTipView = UIView()
  let blockedTipLabel = UILabel()
  let blockedTipIcon = UIImageView()
  let imageScrollView = UIScrollView()
  // TiebaGIFImageView：GIF 档由 TiebaGIFPlayer 逐帧渲染，静态档当普通 UIImageView 用。
  var imageViews: [TiebaGIFImageView] = []
  var imageCaptions: [UILabel] = []
  var failedImages = Set<Int>()
  var imagePlaceholderViews: [TiebaPostPlaceholderView] = []
  var videoPlaceholderViews: [TiebaPostPlaceholderView] = []
  let imageBadge = UILabel()
  /// GIF 角标（对齐 Kotlin 版：GIF 图右下角小黑标；.feed 行已有同款）。
  /// [修复④a] **每张图各一个角标**：原来整行共用 `gifBadge` 一个 label，一行多图时后亮的角标会覆盖
  /// 前一个的位置（用户实测的「有的有有的没有」）。改为一图一标，挂在图自己的视图上。
  var gifBadges: [ObjectIdentifier: UILabel] = [:]
  var videoViews: [TiebaInlineVideoView] = []
  var audioViews: [TiebaAudioPillView] = []
  let subPostsControl = TiebaPostHitControl(frame: .zero)
  let subPostsBox = UIView()
  // 楼中楼预览同样是 TextNode：两行截断（truncationType = .end，与 UILabel 的 byTruncatingTail 同口径）。
  // 名字不再单独一个 UILabel —— 它与冒号、正文合成同一条富文本（见 TiebaPostRowText.subPostLine），
  // 否则两个排版引擎在同一行盒里的首行基线会差出一两个点。
  var subPostTextNodes: [TiebaImmediateTextNode] = []
  let subPostsMoreLabel = UILabel()
  let toolbarView = UIView()
  let toolbarReplyLabel = UILabel()
  /// 只看楼主 / 排序 = 仅主贴 masthead 使用的两只玻璃胶囊（E7）：回复行不建、不挂，
  /// 首次进入 hero 行时才装配 —— 每屏几十个回复 Cell 不再各预建两只玻璃按钮。
  lazy var seeLzButton = TiebaPostPillButton(type: .system)
  lazy var sortButton = TiebaPostPillButton(type: .system)
  var toolbarPillsInstalled = false
  /// 回复行底部发丝线（E2：1px，`contentX … 屏宽-16`；父楼用色阶带分层，不画）。
  let hairlineView = UIView()
  /// 父楼「展开全文」：父楼默认 5 行，放不下时出现；点击原地重建父楼模型（不 push 新页）。
  let contextExpandButton = UIButton(type: .system)
  /// 父楼展开回调：Subposts 页接管，用 `expandedContext()` 重建父楼并重贴。
  var onExpandContext: (() -> Void)?

  var model: TiebaPostRowModel?
  var palette: TiebaFeedRowPalette = .default
  /// 最近一次完整落色的色板：列表每次出队都先 applyPalette，同色板直接短路，
  /// 避免滚动复用期重复刷所有标签/胶囊/投票与工具栏布局。
  var lastAppliedPalette: TiebaFeedRowPalette?
  /// 上一次真正贴上的互动态：只在状态变化时放飞一只弹簧，首屏/重复 apply 不播。
  var observedIsAgree: Bool?
  var observedLikeText = ""
  var lastLikeSymbolName = ""
  var hasConfiguredMenuIcon = false
  var observedToolbarSeeLz: Bool?
  var observedToolbarSort: TiebaThreadSort?
  /// F-B 投票：上一次的已选集合，投票结果变化时给整张卡一个合成层脉冲（Reduce Motion 下跳过）。
  var observedPolledIndexes: [Int]?
  /// iPad 指针悬停：只挂在交互控件上，不改变触摸/滚动；强引用交给行视图持有。
  var pointerInteractions: [TiebaPointerInteraction] = []
  /// 头像视图会按主贴/回复尺寸重建，悬停对象必须跟着更新 customInteractionView。
  var avatarPointerInteraction: TiebaPointerInteraction?

  override init(frame: CGRect) {
    super.init(frame: frame)
    // [Alpha 混合] 扁平档楼层面铺满不透明系统底（省掉整层 alpha 混合）；卡片档
    // 楼层面保持透明，页底（grouped 灰）要透出来。改档时行实例会被重配复用，
    // 由列表容器统一重刷 + prepareForReuse 兜底（见 applyFlatSurface）。
    applyFlatSurface()
    clipsToBounds = true
    buildSubviews()
    // 空白菜单和标题菜单在 apply 时按需安装。
    // E7：正文链接的 VoiceOver 树只在旁白开启时构建；开关切换时补建/清空一次。
    // 通知改由列表容器统一监听后分发到在屏行（此前每个楼层各挂一条 observer，
    // 预取/复用的行也各自占一次主队列回调）。
    // 正文 layout 已是不可变快照；绘制移到后台，主线程只贴 layer.contents。
    textNode.layer.drawsAsynchronously = true
    // 楼中楼预览同样吃测量期 layout（E1/P0-4）：绘制也丢到后台，滚动时不再阻塞主线程。
    for node in subPostTextNodes {
      node.layer.drawsAsynchronously = true
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// 首次 apply 可能发生在行还没接进 VC 视图树时（diffable 预配/离屏复用），
  /// 那时取不到宿主会把投票卡隐藏；接入窗口后按当前模型补一次可见性。
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      cancelImageWorkForOffscreen()
    }
    guard window != nil, let model else { return }
    let plan = model.plan
    layoutPoll(model: model, plan: plan)
    updateReadingOrder()
    extendImageLoadWindow(offsetX: imageScrollView.contentOffset.x)
  }

  /// 帖子页的 GIF 自动播放：HEAD 探测动图档（big_cdn_src，零流量）命中 → 拉
  /// 动图档（Gifu 逐帧）并亮角标。列表卡片（TiebaFeedRowView）同判定但只亮标
  /// 不播——播放入口按用户口径只在进帖与大图查看器。
  /// 帧重采样目标是「视图尺寸 与 源像素/屏幕 scale 取小」：Gifu 的帧位图 =
  /// 目标点尺寸 × 设备 scale，不加上界的话小源（540×960）会被上采样到 3×、
  /// 每帧 6MB+；缓冲窗 8 帧与查看器同口径（内存 = 单帧 × 8）。
  /// 每格一份探测代次（视图身份 → 代次）。
  /// 改前症状：行级单计数器被 layoutImages 循环里每张图各自自增 ⇒ N 图行只有**最后一格**的探测
  /// 回调能通过代次判定，其余格的 GIF 角标不亮、动画不起播。
  /// 改后行为：代次按格（视图）隔离，同格重配才作废旧探测；换行/复用时整表清空。
  var gifProbeGenerations: [ObjectIdentifier: Int] = [:]
  /// 在途 GIF 探测任务（按格）：复用/换行/离屏时取消，避免迟到 HEAD 回贴旧行。
  var gifProbeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
  /// 图片带懒加载窗口记账：已发过请求的下标（幂等；换行/复用/离屏清空）。
  var loadedImageIndexes: Set<Int> = []
  /// 当前懒加载窗口（可见 + 2 格）：窗口不变时不再重复扫描/取消。
  var imageLoadWindow: Range<Int> = 0..<0
  /// 当前图片懒加载对应的行身份（pageKey#index + 图片几何/档位）；同行重配保留窗口。
  var imageLoadRowKey = ""
  /// 表情到达回调的合并代次/待执行标记（一次 runloop 只升级/重排一次）。
  var emojiCallbackGeneration = 0
  var emojiUpgradeScheduled = false
  /// 工具栏排序药丸的箭头图片缓存（颜色不变不重建 UIImage）。
  var cachedSortChevronTint: UIColor?
  var cachedSortChevronImage: UIImage?
  /// 排序菜单缓存（按当前选中档位）：UIMenu/UIAction 不每次更新重建。
  var cachedSortMenus: [TiebaThreadSort: UIMenu] = [:]
}

/// 视觉可小于 44 的阅读行控件（头像等）：命中框扩到 44×44，布局帧不变。
final class TiebaPostHitControl: UIControl {
  var minimumHitSide: CGFloat = 44

  override init(frame: CGRect) {
    super.init(frame: frame)
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
  }

  var hitFrame: CGRect {
    let dx = max((minimumHitSide - bounds.width) / 2, 0)
    let dy = max((minimumHitSide - bounds.height) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy)
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    hitFrame.contains(point)
  }
}

/// 工具栏胶囊：frame 是 ≥44pt 的命中框，内部 pill 保持 30pt 视觉高度。
///
/// 2026-12 视觉规范：不再叠玻璃材质/阴影/高光边；未选中是中性次级面（secondary
/// surface + 细边框），选中态仍用浅品牌底 + 品牌文字（圆角统一 6pt）。
final class TiebaPostPillButton: UIButton {
  private let pill = UIView()
  private let tintOverlay = UIView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    pill.isUserInteractionEnabled = false
    pill.layer.cornerCurve = .continuous
    insertSubview(pill, at: 0)
    tintOverlay.isUserInteractionEnabled = false
    tintOverlay.layer.cornerCurve = .continuous
    tintOverlay.clipsToBounds = true
    pill.addSubview(tintOverlay)
  }

  convenience init(type: UIButton.ButtonType) {
    self.init(frame: .zero)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func setPill(background: UIColor) {
    tintOverlay.backgroundColor = background
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // UIButton 懒加载的 imageView/titleLabel 会插到 pill 下方（imageView 甚至直接
    // 被旧顺序压在底色下），箭头只剩文字：每次布局把 pill 压到最底层，再按
    // 「标题 + 4pt 间距 + 箭头」整体几何居中，避免系统按钮旧边距把内容推偏。
    sendSubviewToBack(pill)
    let fontLine = titleLabel?.font.lineHeight ?? 16
    let visualHeight = min(bounds.height, max(30, ceil(fontLine) + 10))
    let nextFrame = CGRect(
      x: 0,
      y: (bounds.height - visualHeight) / 2,
      width: bounds.width,
      height: visualHeight
    )
    pill.frame = nextFrame
    tintOverlay.frame = pill.bounds
    let radius = TiebaDesignSystem.Radius.micro
    pill.layer.cornerRadius = radius
    tintOverlay.layer.cornerRadius = radius
    let traits = traitCollection
    let scale = max(traits.displayScale, 1)
    pill.backgroundColor = TiebaChromeTheme.current.surface(.secondary)
    pill.layer.borderWidth = TiebaDesignSystem.Surface.borderWidth(displayScale: scale)
    pill.layer.borderColor = TiebaDesignSystem.Surface.borderColor()
      .resolvedColor(with: traits)
      .cgColor
    pill.layer.shadowOpacity = 0
    pill.layer.shadowRadius = 0
    pill.layer.shadowOffset = .zero
    pill.layer.shadowPath = nil
    layoutPillContent()
  }

  /// 标题与箭头作为一组在药丸内水平居中（箭头始终在标题右侧）。
  private func layoutPillContent() {
    guard bounds.width > 0, bounds.height > 0, let titleLabel else { return }
    let titleSize = titleLabel.sizeThatFits(bounds.size)
    let titleWidth = ceil(titleSize.width)
    let titleHeight = ceil(titleSize.height)
    let image = imageView?.image
    let imageSize = image?.size ?? .zero
    let hasImage = image != nil && imageSize.width > 0.5
    let gap: CGFloat = hasImage ? 4 : 0
    let totalWidth = titleWidth + gap + (hasImage ? ceil(imageSize.width) : 0)
    let startX = max((bounds.width - totalWidth) / 2, 0)
    titleLabel.frame = CGRect(
      x: startX,
      y: (bounds.height - titleHeight) / 2,
      width: titleWidth,
      height: titleHeight
    )
    if hasImage, let imageView {
      imageView.frame = CGRect(
        x: startX + titleWidth + gap,
        y: (bounds.height - imageSize.height) / 2,
        width: ceil(imageSize.width),
        height: ceil(imageSize.height)
      )
      bringSubviewToFront(imageView)
    }
    bringSubviewToFront(titleLabel)
  }
}

// MARK: - 找宿主 VC / 视图

enum TiebaViewHosts {
  @MainActor
  static func viewController(for view: UIView) -> UIViewController? {
    var responder: UIResponder? = view
    while let current = responder {
      if let controller = current as? UIViewController { return controller }
      responder = current.next
    }
    return nil
  }
}

// MARK: - 行内扩展动作（F-B 投票 / F-C 点踩）

/// 行内扩展动作宿主：投票/点踩都要「网络状态机 + 单行模型重建」，由帖子页 VC 实现。
/// 楼中楼等不支持的宿主（父卡也复用同一个行视图）在 apply 时拿不到本协议，
/// 行视图会隐藏投票卡与踩按钮 —— 绝不出现点了没反应的死按钮。
@MainActor
protocol TiebaPostRowInlineActionHost: AnyObject {
  func pollSelection(for postId: String) -> (choices: Set<Int>, pending: Bool)
  func postRow(_ row: TiebaPostRowView, didRequestPollVoteFor postId: String, optionIndex: Int?)
  func postRow(_ row: TiebaPostRowView, didRequestDisagreeFor postId: String)
}

/// 投票选项行：底层一条按得票占比绘制的浅色进度条（CAShapeLayer，只改 path、不参与
/// 布局动画），上层选项文本 + 占比/票数 + 选中对勾。动效只有选中态的 transform 脉冲
/// （TiebaInteractiveMotion，合成层）；Reduce Motion 下 pulse 自身退化为无动画。
final class TiebaPollOptionControl: UIControl {
  private let fillLayer = CAShapeLayer()
  private let titleLabel = UILabel()
  private let detailLabel = UILabel()
  private let checkView = UIImageView()

  /// 服务器给的选项序号（PbPollOption.id，从 1 起），投票请求用它。
  private(set) var optionIndex = 0
  private var fillRatio: CGFloat = 0
  private var isChosen = false
  private var detailTextWidth: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.cornerRadius = TiebaDesignSystem.Radius.micro
    layer.cornerCurve = .continuous
    clipsToBounds = true
    fillLayer.fillColor = UIColor.clear.cgColor
    layer.addSublayer(fillLayer)
    titleLabel.font = TiebaPostRowLayout.pollOptionFont
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    addSubview(titleLabel)
    detailLabel.font = TiebaPostRowLayout.pollOptionDetailFont
    detailLabel.numberOfLines = 1
    detailLabel.textAlignment = .right
    addSubview(detailLabel)
    checkView.image = TiebaSymbols.image("checkmark", pointSize: 13, weight: .semibold)
    checkView.contentMode = .scaleAspectFit
    checkView.isHidden = true
    addSubview(checkView)
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let height = bounds.height
    let width = bounds.width
    let inset = TiebaPostRowLayout.pollOptionTextInset
    let checkSide: CGFloat = isChosen ? 16 : 0
    checkView.frame = isChosen
      ? CGRect(x: inset, y: (height - checkSide) / 2, width: checkSide, height: checkSide)
      : .zero
    let textX = inset + (isChosen ? checkSide + 6 : 0)
    let detailX = width - inset - detailTextWidth
    titleLabel.frame = CGRect(
      x: textX,
      y: 0,
      width: max(detailX - textX - TiebaPostRowLayout.pollOptionDetailGap, 0),
      height: height
    )
    detailLabel.frame = CGRect(x: detailX, y: 0, width: detailTextWidth, height: height)
    // 进度条只走 path（layer 内容），不参与 UIView 布局动画。
    let fillWidth = max(0, min(fillRatio, 1)) * width
    let corner = min(CGFloat(TiebaDesignSystem.Radius.micro), max(fillWidth / 2, 0))
    fillLayer.frame = bounds
    fillLayer.path = UIBezierPath(
      roundedRect: CGRect(x: 0, y: 0, width: fillWidth, height: height),
      cornerRadius: corner
    ).cgPath
  }

  /// 一帧内配置完选项（文本/占比/选中态/可交互），不触发任何动画。
  func configure(
    poll: TiebaThreadPoll,
    option: TiebaThreadPollOption,
    palette: TiebaFeedRowPalette,
    chosen: Bool, interactive: Bool
  ) {
    optionIndex = option.index
    fillRatio = poll.displayTotal > 0 ? CGFloat(poll.ratio(of: option)) : 0
    isChosen = chosen
    // 字体按当前 Dynamic Type 现取（computed 变量有缓存），复用控件跨字号档也能同步。
    titleLabel.font = TiebaPostRowLayout.pollOptionFont
    detailLabel.font = TiebaPostRowLayout.pollOptionDetailFont
    titleLabel.text = option.text
    let detail = TiebaPostRowLayout.pollOptionDetailText(poll, option: option)
    detailLabel.text = detail
    detailTextWidth = ceil(TiebaSimpleText.singleLineWidth(
      detail,
      font: TiebaPostRowLayout.pollOptionDetailFont
    ))
    titleLabel.textColor = palette.text
    detailLabel.textColor = TiebaAccessibleColors.metadata
    checkView.tintColor = palette.primary
    checkView.isHidden = !isChosen
    let traits = traitCollection
    layer.borderWidth = isChosen ? 1 : 0
    layer.borderColor = (isChosen ? palette.primary : UIColor.clear)
      .resolvedColor(with: traits)
      .cgColor
    fillLayer.fillColor = (isChosen
      ? palette.primary.withAlphaComponent(0.16)
      : UIColor.tertiarySystemFill)
      .resolvedColor(with: traits)
      .cgColor
    isUserInteractionEnabled = interactive
    accessibilityLabel = TiebaPostRowLayout.pollOptionAccessibilityText(poll, option: option)
    accessibilityTraits = isChosen ? [.button, .selected] : .button
    if !interactive { accessibilityTraits.insert(.notEnabled) }
    setNeedsLayout()
  }
}
