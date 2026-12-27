// TiebaSimpleRowModel —— 行模型/测量/行视图（从 TiebaSimpleRows 拆出）
//
// 由 TiebaSimpleRows.swift 拆出（单文件 >1000 行 → 拆分，逐字搬运，未改一行逻辑）。
// 拆分纪律见 docs/uikit-migration/35-铁律-自检配方.md §4。

import UIKit
import Nuke
import NukeExtensions

// MARK: - 页面级缓存（本批行专用；与 TiebaRowMetrics 并列）

/// 分宽度保存输入与高度，重模型按内容身份和量化宽度跨页复用。
public nonisolated final class TiebaSimpleRowMetrics: @unchecked Sendable {
  public static let shared = TiebaSimpleRowMetrics()

  private struct PageKey: Hashable {
    let pageKey: String
    let width: CGFloat
  }

  /// 行内容存储：键 =（内容身份, 量化宽度）。
  /// 行预算 512 ≈ 旧整页 LRU(8) × 每页 64 行；本族模型很轻（几个 label），去重后能盖住
  /// 消息/搜索/主页这类长页。
  private let rows = TiebaRowStore<TiebaRowCacheKey, TiebaSimpleRowModel>(maxRows: 512)

  /// 强类型通用行源（零 [String: Any] 路径专用，支持换宽同步补测）。
  private struct Page {
    let keys: [TiebaRowCacheKey]
    let inputs: [TiebaTypedSimpleRow]
    let heights: [CGFloat]
    var count: Int { keys.count }
    var indices: Range<Int> { keys.indices }
    subscript(index: Int) -> TiebaRowCacheKey { keys[index] }
  }

  private let pages = TiebaPageStore<PageKey, Page>(
    maxPages: 32,
    pinKey: { $0.pageKey }
  )

  private init() {
    // 系统内容尺寸档（动态字体）变化 → 已测高度全部失效（UIFontMetrics 随之变）。
    // 行级缓存键只含内容身份 + 宽度、**不含字号档**：不整体作废的话，消息/搜索/浏览历史
    // 这一族会永久停在旧字号旧行高（feed 族同一通知已这么清，见 TiebaRowMetrics.init）。
    NotificationCenter.default.addObserver(
      forName: UIContentSizeCategory.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.invalidateAll()
    }
  }

  /// 内存告警：只裁掉最久未用的行 / 页索引，保留最近读过的行与在显页。
  func applyMemoryBudget() {
    rows.trim(toCost: TiebaPerformanceCenter.currentSnapshot().budget.layoutModelBytes / 4)
  }

  private func retainModel(_ model: TiebaSimpleRowModel, for key: TiebaRowCacheKey) {
    // 固定对象开销加按行高估算的排版成本，已 pin 的可见行优先。
    rows.insert(model, forKey: key, cost: 8192 + Int(model.measuredHeight) * 32)
    applyMemoryBudget()
  }

  func clearMemoryCache() {
    rows.trim(to: 64)
    pages.evictUnpinned(keepingRecent: 2)
  }

  /// 丢弃全部缓存（字号档变化时用）。行内容存储是**跨页**共享的：只清页索引会留下
  /// 「别的页还在引用」的旧测量（字号变了却复用旧高度）。
  private func invalidateAll() {
    pages.removeAll()
    rows.removeAll()
  }

  /// 0.5pt 量化统一走 TiebaLayout（全仓唯一实现；本入口保留给既有调用方）。
  static func quantize(_ width: CGFloat) -> CGFloat {
    TiebaLayout.quantize(width)
  }

  /// 纯强类型通用行后台测量（零 [String: Any]）。
  public func prepareTypedRowsBlocking(
    pageKey: String,
    rows inputs: [TiebaTypedSimpleRow],
    containerWidth: CGFloat,
    identities: [TiebaRowDiff.Entry.Identity]
  ) {
    guard let width = gate(pageKey: pageKey, containerWidth: containerWidth), !inputs.isEmpty else { return }
    let keys = identities.map { TiebaRowCacheKey(identity: $0, width: width) }
    guard keys.count == inputs.count else { return }
    let page = PageKey(pageKey: pageKey, width: width)
    let previous = pages.value(forKey: page)
    var heights: [CGFloat] = []
    heights.reserveCapacity(keys.count)
    for (index, key) in keys.enumerated() {
      if Task.isCancelled { return }
      if let previous, previous.indices.contains(index), previous[index] == key {
        heights.append(previous.heights[index])
        continue
      }
      if let cached = rows.value(forKey: key) {
        heights.append(cached.measuredHeight)
        continue
      }
      let model = TiebaSimpleRowModel(pageKey: pageKey, index: index, typed: inputs[index], containerWidth: width)
      heights.append(model.measuredHeight)
      // 首屏与追加后缀保留重模型，长页中段只存输入和权威高度。
      if keys.count <= 512 || index < 32 || index >= keys.count - 32 {
        retainModel(model, for: key)
      }
    }
    guard !Task.isCancelled else { return }
    let snapshot = Page(keys: keys, inputs: inputs, heights: heights)
    TiebaPageBatch.stage { [pages] in pages.publish(snapshot, forKey: page) }
  }

  func preparedHeight(pageKey: String, width: CGFloat, index: Int, identity: TiebaRowDiff.Entry.Identity) -> CGFloat? {
    guard let page = pages.value(forKey: PageKey(pageKey: pageKey, width: TiebaLayout.quantize(width))),
          page.indices.contains(index), page[index].identity == identity else { return nil }
    return page.heights[index]
  }

  public func rowHeight(pageKey: String, containerWidth: CGFloat, index: Int) -> CGFloat? {
    guard let page = pages.value(forKey: PageKey(pageKey: pageKey, width: TiebaLayout.quantize(containerWidth))), page.indices.contains(index) else { return nil }
    return page.heights[index]
  }

  /// 取行模型（位置 → 内容键 → 行内容存储）。
  public func row(pageKey: String, containerWidth: CGFloat, index: Int) -> TiebaSimpleRowModel? {
    let width = TiebaSimpleRowMetrics.quantize(containerWidth)
    guard let keys = pages.value(forKey: PageKey(pageKey: pageKey, width: width)),
          index >= 0, index < keys.count else { return nil }
    return rows.value(forKey: keys[index])
  }

  /// **内容键查询**（列表侧用：TiebaKindItem.identity 就是它）：与 pageKey、与页索引的
  /// 整页淘汰都无关 —— 同一行内容在任何页里都命中同一份测量。
  public func row(
    identity: TiebaRowDiff.Entry.Identity,
    containerWidth: CGFloat
  ) -> TiebaSimpleRowModel? {
    let width = TiebaSimpleRowMetrics.quantize(containerWidth)
    return rows.value(forKey: TiebaRowCacheKey(identity: identity, width: width))
  }

  // MARK: - 内部

  private func gate(pageKey: String, containerWidth: CGFloat) -> CGFloat? {
    guard !pageKey.isEmpty, containerWidth > 0 else { return nil }
    return TiebaSimpleRowMetrics.quantize(containerWidth)
  }

  /// **单行同步补测**（与 TiebaRowMetrics.ensureFeedRow 同款）：用内容键对应的强类型源
  /// 在当前宽度重测一次并写回内容键存储。
  /// - Returns: nil = 这一行确实没有强类型源可重测，调用方应重推而不是编高度。
  public func ensureRow(
    identity: TiebaRowDiff.Entry.Identity,
    pageKey: String,
    index: Int,
    containerWidth: CGFloat
  ) -> TiebaSimpleRowModel? {
    let width = TiebaSimpleRowMetrics.quantize(containerWidth)
    guard width > 0 else { return nil }
    let key = TiebaRowCacheKey(identity: identity, width: width)
    if let cached = rows.value(forKey: key) { return cached }
    let page = pages.value(forKey: PageKey(pageKey: pageKey, width: width))
      ?? pages.newest { $0.pageKey == pageKey }
    guard let page, page.indices.contains(index), page[index].identity == identity else { return nil }
    let typed = page.inputs[index]
    let model = TiebaSimpleRowModel(pageKey: pageKey, index: index, typed: typed, containerWidth: width)
    retainModel(model, for: key)
    return model
  }

  /// 可见窗口保护：在显行永不参与 512 行预算淘汰，避免长列表滚动缺行白屏。
  private let pinLock = NSLock()
  private var visibleKeys: [UUID: [TiebaRowCacheKey]] = [:]

  func setPinnedIdentities(_ identities: [TiebaRowDiff.Entry.Identity], width: CGFloat, owner: UUID) {
    let keys = identities.map { TiebaRowCacheKey(identity: $0, width: TiebaLayout.quantize(width)) }
    pinLock.withLock {
      guard visibleKeys[owner] ?? [] != keys else { return }
      visibleKeys[owner] = keys.isEmpty ? nil : keys
      rows.setPinnedKeys(visibleKeys.values.joined())
    }
  }


}

// MARK: - 行视图

/// 通用行视图：四变体共用一组子视图，按模型显示/摆放（绘制期零测量）。
/// 交互：整行点击由列表 cell 上报（本批界面没有行内按钮/长按菜单，所以本视图
/// 不挂任何手势）；无障碍整行一个 element（label 由上层下发）。
public final class TiebaSimpleRowView: UIView {
  // MARK: 接口

  /// 主题色板（列表下发；只影响绘制，不触发重测）。
  public var palette: TiebaSimpleRowPalette = .default {
    didSet {
      guard palette != oldValue else { return }
      applyPalette()
    }
  }

  private var model: TiebaSimpleRowModel?
  // 搜索词属于当前结果页。同一条用户/吧记录可跨查询共享测量缓存。
  private var highlightQuery = ""

  private func updateSearchHighlight() {
    var query = ""
    if showsBottomHairline, model?.variant == .user {
      var responder = next
      while let current = responder {
        if let search = current as? TiebaSearchViewController {
          query = search.keyword
          break
        }
        responder = current.next
      }
    }
    guard query != highlightQuery else { return }
    highlightQuery = query
    labelTextCache.removeAll(keepingCapacity: true)
    refreshTextColors()
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil { updateSearchHighlight() }
  }

  /// 连续简单行底部分割线（默认 false = 存量列表绘制完全不变）。
  /// 搜索页的贴吧/用户结果由宿主开启，与帖子 forumStyle 行共享同一细线口径。
  public var showsBottomHairline = false {
    didSet {
      guard showsBottomHairline != oldValue else { return }
      bottomHairline.isHidden = !showsBottomHairline
      setNeedsLayout()
    }
  }

  /// 文本着色结果缓存：同一 (attributed 对象身份, label.textColor) 不重新拷贝
  /// NSMutableAttributedString、不重复写 label.attributedText。resetContent 清空。
  private struct LabelTextCacheKey {
    let attributed: NSAttributedString?
    let color: UIColor?
  }
  private var labelTextCache: [ObjectIdentifier: LabelTextCacheKey] = [:]

  /// 作者点击命中区（迁移前的行内子交互）：user/message 变体的头像框 + 昵称框。
  /// message 行的两者在旧实现里都包在头像/昵称两个可点容器里（消息行），
  /// 点它们进作者主页、点其余
  /// 部分进帖子——命中区在 layoutSubviews 里落，列表按点判定后发对应 region。
  private var authorHitFrames: [CGRect] = []

  /// 整行按压反馈闸门：只有可点的 user/message 变体参与。section/summary 没有
  /// 点击行为，缩一下会给出"这行可点"的错误暗示（与 VoiceOver 的 .button 判定同源）。
  private var isPressFeedbackEnabled = false

  /// 命中区域判定（point = 行视图坐标；列表侧 cell 传入）。
  /// 返回 "avatar"（作者点击区）或 "card"（整卡）。
  public func hitRegion(atPoint point: CGPoint) -> String {
    for frame in authorHitFrames where frame.contains(point) {
      return "avatar"
    }
    return "card"
  }

  /// 赋值（列表侧已按宽度查好模型）：复位 → 配置 → 重排。
  /// 同一个模型实例再次下发（无变动的重配 / 滚动回收前的重复赋值）直接早退：
  /// 色板变化由 palette.didSet 负责 applyPalette，这里重做只会白取消重发头像、
  /// 重建文本属性串并触发一次多余布局。
  public func apply(model: TiebaSimpleRowModel?) {
    if let model, self.model === model {
      updateSearchHighlight()
      return
    }
    self.model = model
    resetContent()
    guard let model else {
      isPressFeedbackEnabled = false
      isAccessibilityElement = false
      return
    }
    isAccessibilityElement = true
    accessibilityLabel = model.accessibilityLabel
    // 只有 user/message 行可点（头像/整卡）；section/summary 无点击行为，
    // 标 .button 会让 VoiceOver 误报"按钮"。
    switch model.variant {
    case .user, .message:
      accessibilityTraits = .button
      isPressFeedbackEnabled = true
    case .section, .summary:
      accessibilityTraits = []
      isPressFeedbackEnabled = false
    }
    configure(with: model)
    setNeedsLayout()
  }

  /// 复用前复位（取消在途图片请求、清文本、藏全部子视图、归位动画）。
  public func prepareForReuse() {
    model = nil
    isPressFeedbackEnabled = false
    accessibilityLabel = nil
    accessibilityTraits = []
    resetContent()
    // 复位行视图自身的按压态：复用瞬间若手指仍按在旧行上，本视图会被换上新
    // 模型，必须把 layer.transform 与在途的 tieba.liquid.press 动画一起清掉，
    // 否则新行会短暂停在缩态（与 TiebaPostRowView 的 prepareForReuse 同款）。
    TiebaMotionWiring.resetPressFeedback(self)
  }

  /// 首屏入场：参数与其余三族共用 TiebaEntrance。
  public func playEntranceAnimation(index: Int) {
    TiebaEntrance.play(on: self, index: index)
  }

  // MARK: 按压反馈（液态缩入 / 弹簧回弹）

  /// 整行点击的按压反馈：按下缩到 0.97，松手/取消弹回。只动 layer.transform
  /// （合成层），不改约束、不触发布局。双闸门：
  /// · 是否可播 —— user/message 可点行（isPressFeedbackEnabled）；
  /// · 是否动画 —— TiebaMotionWiring.isPressFeedbackAnimated（滚动/惯性期降级为
  ///   立即到位，与其余按压控件同一闸门）+ TiebaLiquidAnimation 内部的 Reduce
  ///   Motion 兜底（RM 下直接落终态，不播弹簧）。
  /// 滚动开始时 UIKit 会补一个 touchesCancelled，所以上下滑不会把行留在缩态。
  public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesBegan(touches, with: event)
    guard isPressFeedbackEnabled else { return }
    TiebaLiquidAnimation.press(
      self,
      isPressed: true,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesEnded(touches, with: event)
    releasePressFeedback()
  }

  public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesCancelled(touches, with: event)
    releasePressFeedback()
  }

  private func releasePressFeedback() {
    guard isPressFeedbackEnabled else { return }
    TiebaLiquidAnimation.press(
      self,
      isPressed: false,
      animated: TiebaMotionWiring.isPressFeedbackAnimated
    )
  }

  // MARK: 子视图

  private let cardView = UIView()
  private let avatarView = UIImageView()
  private let avatarInitialLabel = UILabel()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let threadLabel = UILabel()
  private let timeLabel = UILabel()
  private let badgeView = UIView()
  private let badgeLabel = UILabel()
  private let chevronView = UIImageView()
  private let unreadDotView = UIView()
  private let typeIconView = UIImageView()
  private let sectionDotView = UIView()
  private let countChipView = UIView()
  private let countChipLabel = UILabel()
  private let iconBoxView = UIView()
  private let iconView = UIImageView()
  private let bottomHairline = UIView()

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    isAccessibilityElement = true

    cardView.isUserInteractionEnabled = false
    // cardView 只当卡片底（底色/圆角/描边）：内容一律挂行视图、按行坐标摆放
    //（四个 layout* 的算式都是行坐标）。挂进 cardView 会再叠一层卡片原点，
    // marginH/marginV ≠ 0 的行（搜索吧卡 10/6、分组标题 28/0）就卡片内留白、不居中。
    addSubview(cardView)

    // 消除离屏渲染：avatarInitialLabel 与 avatarView 平级（首字在下、头像图在上），
    // 两者均为无子视图的叶子层，圆形裁切走 GPU 单趟着色器，不再触发离屏渲染。
    avatarInitialLabel.textAlignment = .center
    avatarInitialLabel.numberOfLines = 1
    avatarInitialLabel.isHidden = true
    avatarInitialLabel.clipsToBounds = true
    // 首字随 Dynamic Type / 应用字号缩放；上限钳在圆内（configureAvatar 设字体），
    // 再配缩字兜底，避免超大字号档把一两个字母撑出圆形头像。
    avatarInitialLabel.adjustsFontForContentSizeCategory = true
    avatarInitialLabel.adjustsFontSizeToFitWidth = true
    avatarInitialLabel.minimumScaleFactor = 0.6
    addSubview(avatarInitialLabel)
    avatarView.clipsToBounds = true
    avatarView.contentMode = .scaleAspectFill
    addSubview(avatarView)

    for label in [titleLabel, subtitleLabel, threadLabel, timeLabel, badgeLabel, countChipLabel] {
      label.numberOfLines = 1
      label.isHidden = true
      label.lineBreakMode = .byTruncatingTail
    }
    addSubview(titleLabel)
    addSubview(subtitleLabel)
    addSubview(threadLabel)
    addSubview(timeLabel)

    badgeView.isHidden = true
    badgeView.clipsToBounds = false
    addSubview(badgeView)
    badgeView.addSubview(badgeLabel)

    chevronView.contentMode = .scaleAspectFit
    chevronView.isHidden = true
    addSubview(chevronView)

    unreadDotView.isHidden = true
    addSubview(unreadDotView)

    typeIconView.contentMode = .scaleAspectFit
    typeIconView.isHidden = true
    addSubview(typeIconView)

    sectionDotView.isHidden = true
    addSubview(sectionDotView)

    countChipView.isHidden = true
    countChipView.clipsToBounds = false
    addSubview(countChipView)
    countChipLabel.isHidden = true
    countChipView.addSubview(countChipLabel)

    iconBoxView.isHidden = true
    iconBoxView.clipsToBounds = false
    addSubview(iconBoxView)
    iconView.contentMode = .scaleAspectFit
    iconBoxView.addSubview(iconView)

    bottomHairline.isHidden = true
    bottomHairline.isUserInteractionEnabled = false
    bottomHairline.backgroundColor = TiebaForumSurface.hairlineColor
    addSubview(bottomHairline)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  // MARK: 复位与配色

  private func resetContent() {
    cancelRequest(for: avatarView)
    highlightQuery = ""
    labelTextCache.removeAll(keepingCapacity: true)
    authorHitFrames.removeAll(keepingCapacity: true)
    avatarView.image = nil
    avatarInitialLabel.text = nil
    avatarInitialLabel.isHidden = true
    for label in [titleLabel, subtitleLabel, threadLabel, timeLabel, badgeLabel, countChipLabel] {
      label.attributedText = nil
      label.isHidden = true
    }
    for view in [badgeView, chevronView, unreadDotView, typeIconView, sectionDotView,
                 countChipView, iconBoxView] {
      view.isHidden = true
    }
    if showsBottomHairline {
      bottomHairline.backgroundColor = TiebaForumSurface.hairlineColor
      bottomHairline.isHidden = false
    } else {
      bottomHairline.isHidden = true
    }
    chevronView.image = nil
    typeIconView.image = nil
    iconView.image = nil
    layer.removeAllAnimations()
    alpha = 1
    transform = .identity
  }

  /// 色板应用：先落各视图底色/描边，再按色板重贴已配置文本的颜色。
  /// ⚠️ attributed 串里没有颜色属性，颜色在 setText 里按 label.textColor 补——
  /// 所以换主题 = 改 textColor + 重贴一次（不重测、不重建串）。
  private func applyPalette() {
    guard let model else { return }
    cardView.backgroundColor = model.backgroundColor ?? .clear
    cardView.layer.cornerRadius = model.cornerRadius
    cardView.layer.cornerCurve = .continuous
    if let borderColor = model.borderColor, model.borderWidth > 0 {
      cardView.layer.borderWidth = model.borderWidth
      cardView.layer.borderColor = borderColor.cgColor
    } else {
      cardView.layer.borderWidth = 0
    }
    badgeView.backgroundColor = model.badgeBackgroundColor ?? palette.base.chip
    countChipView.backgroundColor = model.countChipBackgroundColor ?? palette.surfaceSecondary
    unreadDotView.backgroundColor = model.unreadDotColor ?? palette.base.primary
    sectionDotView.backgroundColor = model.sectionDotColor ?? palette.base.primary
    iconBoxView.backgroundColor = model.iconBoxColor ?? palette.groupFill
    iconView.tintColor = model.iconColor ?? palette.base.primary
    typeIconView.tintColor = model.typeIconColor ?? palette.base.primary
    chevronView.tintColor = model.chevronColor ?? palette.base.textTertiary
    // 底色挂在首字层（在下），头像图在上透明覆盖；此前挂在 avatarView 会在
    // 无图/加载中把首字整块盖住，首字永远不可见。
    avatarInitialLabel.backgroundColor = palette.base.avatarFallback
    avatarView.backgroundColor = .clear
    avatarInitialLabel.textColor = palette.textOnPrimary
    titleLabel.textColor = palette.base.text
    subtitleLabel.textColor = model.variant == .message
      ? palette.base.textSecondary
      : palette.base.textTertiary
    threadLabel.textColor = palette.base.textTertiary
    timeLabel.textColor = palette.textDisabled
    badgeLabel.textColor = model.badgeTextColor ?? palette.base.primary
    countChipLabel.textColor = model.countChipTextColor ?? palette.base.textTertiary
    refreshTextColors()
  }

  // MARK: 配置

  private func configure(with model: TiebaSimpleRowModel) {
    // 色板必须先落（label.textColor 是 setText 的取色来源）。
    applyPalette()
    switch model.variant {
    case .user:
      configureAvatar(model)
      if model.badgeBlock != nil {
        badgeView.isHidden = false
      }
      if model.showsChevron {
        chevronView.image = TiebaSymbols.image(
          "chevron.right",
          pointSize: max(model.chevronSize, 1),
          weight: symbolWeight(model.chevronWeight)
        )
        chevronView.isHidden = false
      }
    case .message:
      configureAvatar(model)
      if let name = model.typeIconName {
        typeIconView.image = TiebaSymbols.image(name, pointSize: max(model.typeIconSize, 1), weight: .semibold)
        typeIconView.isHidden = false
      }
      unreadDotView.isHidden = !model.isUnread
    case .section:
      countChipView.isHidden = model.countChipBlock == nil
      sectionDotView.isHidden = false
    case .summary:
      if let name = model.iconName {
        iconView.image = TiebaSymbols.image(name, pointSize: max(model.iconSize, 1), weight: .regular)
      }
      iconBoxView.isHidden = false
    }
  }

  /// 按当前模型贴全部文本（configure 与换主题都走这里；幂等）。
  private func refreshTextColors() {
    guard let model else { return }
    // [N4] subtitleLabel 的行数上限随变体复位：message 的正文按 contentBlock 测出的行数（生产方 2 行）绘制，
    // 其余变体的 subtitle 仍是单行 —— 两者必须与测量同源，否则绘制多一行/少一行都会让行高与内容脱节。
    subtitleLabel.numberOfLines = 1
    switch model.variant {
    case .user:
      setText(titleLabel, model.titleBlock)
      setText(subtitleLabel, model.subtitleBlock)
      setText(badgeLabel, model.badgeBlock)
    case .message:
      setText(titleLabel, model.titleBlock)
      subtitleLabel.numberOfLines = model.contentBlock?.lines ?? 1
      setText(subtitleLabel, model.contentBlock)
      setText(threadLabel, model.threadBlock)
      setText(timeLabel, model.timeBlock)
    case .section:
      setText(titleLabel, model.titleBlock)
      setText(countChipLabel, model.countChipBlock)
    case .summary:
      setText(titleLabel, model.titleBlock)
      setText(subtitleLabel, model.subtitleBlock)
    }
  }

  private func configureAvatar(_ model: TiebaSimpleRowModel) {
    let initial = model.avatarInitial
    avatarInitialLabel.isHidden = initial.isEmpty
    if !initial.isEmpty {
      avatarInitialLabel.text = String(initial.prefix(2)).uppercased()
      avatarInitialLabel.font = Self.avatarInitialFont(avatarSize: model.avatarSize)
    }
    if let url = model.avatarURL {
      let pixel = model.avatarSize * max(traitCollection.displayScale, 1)
      loadImage(
        with: TiebaNuke.secureURL(url),
        options: TiebaNuke.options(maxPixel: pixel, mode: .fill),
        into: avatarView
      )
    }
    avatarView.isHidden = false
  }

  /// 头像首字字体：随 Dynamic Type 与应用界面字号缩放，最大不超过圆直径的 62%
  /// （与信息流行头像同一口径），防止无障碍大字号下溢出圆形裁切。
  private static func avatarInitialFont(avatarSize: CGFloat) -> UIFont {
    let baseSize = max(
      round(avatarSize * 0.38) * max(TiebaTypography.uiScale(), 0.1),
      1
    )
    let maximumPointSize = max(avatarSize * 0.62, baseSize)
    return UIFontMetrics(forTextStyle: .body).scaledFont(
      for: UIFont.systemFont(ofSize: baseSize, weight: .semibold),
      maximumPointSize: maximumPointSize
    )
  }

  /// 贴文本（attributed 串只有 font/paragraph，颜色在这里按色板补）。
  private func setText(_ label: UILabel, _ block: TiebaSimpleTextBlock?) {
    let key = ObjectIdentifier(label)
    let color = label.textColor
    if let cached = labelTextCache[key],
       cached.attributed === block?.attributed,
       cached.color == color
    {
      label.isHidden = (block == nil)
      return
    }
    guard let block else {
      label.attributedText = nil
      label.isHidden = true
      labelTextCache[key] = LabelTextCacheKey(attributed: nil, color: color)
      return
    }
    let mutable = NSMutableAttributedString(attributedString: block.attributed)
    mutable.addAttribute(
      .foregroundColor,
      value: color ?? palette.base.text,
      range: NSRange(location: 0, length: mutable.length)
    )
    if !highlightQuery.isEmpty, label === titleLabel || label === subtitleLabel {
      let source = mutable.string as NSString
      var start = 0
      while start < source.length {
        let range = source.range(of: highlightQuery, options: [.caseInsensitive, .widthInsensitive],
          range: NSRange(location: start, length: source.length - start))
        guard range.location != NSNotFound, range.length > 0 else { break }
        mutable.addAttribute(.foregroundColor, value: TiebaHomeAccessibleColor.brandForeground, range: range)
        start = NSMaxRange(range)
      }
    }
    label.attributedText = mutable
    label.isHidden = false
    labelTextCache[key] = LabelTextCacheKey(attributed: block.attributed, color: color)
  }

  private func symbolWeight(_ weight: UIFont.Weight) -> UIImage.SymbolWeight {
    switch weight {
    case .ultraLight: return .ultraLight
    case .thin: return .thin
    case .light: return .light
    case .medium: return .medium
    case .semibold: return .semibold
    case .bold: return .bold
    case .heavy: return .heavy
    case .black: return .black
    default: return .regular
    }
  }

  // MARK: 布局（纯算术；与测量式一一对应）

  public override func layoutSubviews() {
    super.layoutSubviews()
    guard let model else {
      bottomHairline.isHidden = true
      return
    }
    updateSearchHighlight()
    cardView.frame = model.cardFrame
    if showsBottomHairline {
      let thickness = 1 / max(traitCollection.displayScale, 1)
      let inset = model.marginH
      bottomHairline.frame = CGRect(
        x: inset,
        y: bounds.height - thickness,
        width: max(bounds.width - inset * 2, 0),
        height: thickness
      )
      bottomHairline.backgroundColor = TiebaForumSurface.hairlineColor
      bottomHairline.isHidden = false
      bringSubviewToFront(bottomHairline)
    } else {
      bottomHairline.isHidden = true
    }
    // 作者点击命中区每轮重算（其余变体无行内子交互 → 空）。
    authorHitFrames = []
    switch model.variant {
    case .user: layoutUser(model)
    case .message: layoutMessage(model)
    case .section: layoutSection(model)
    case .summary: layoutSummary(model)
    }
  }

  private func layoutUser(_ model: TiebaSimpleRowModel) {
    let content = model.contentFrame
    let avatar = model.avatarSize
    let avatarFrame = CGRect(
      x: content.minX,
      y: content.midY - avatar / 2,
      width: avatar,
      height: avatar
    )
    avatarView.frame = avatarFrame
    avatarView.layer.cornerRadius = avatar / 2
    avatarInitialLabel.frame = avatarFrame
    avatarInitialLabel.layer.cornerRadius = avatar / 2

    var textRight = content.maxX
    if model.showsChevron {
      let size = model.chevronSize
      chevronView.frame = CGRect(
        x: content.maxX - size,
        y: content.midY - size / 2,
        width: size,
        height: size
      )
      textRight = content.maxX - size - model.gap
    }
    let textX = avatarFrame.maxX + model.gap
    let textWidth = max(textRight - textX, 0)
    let titleHeight = max(model.titleBlock?.height ?? 0,
      model.badgeBlock.map { $0.height + model.badgePaddingV * 2 } ?? 0)
    let subtitleHeight = model.subtitleBlock.map { model.subtitleMarginTop + $0.height } ?? 0
    var y = content.midY - (titleHeight + subtitleHeight) / 2
    // 等级徽章内联在标题右侧（bawu userNameRow：Text + 6pt gap + 徽章）。
    var badgeWidth: CGFloat = 0
    if let badge = model.badgeBlock {
      badgeWidth = min(textWidth * 0.5, badge.singleLineWidth + model.badgePaddingH * 2)
    }
    if let title = model.titleBlock {
      let titleWidth = max(textWidth - (badgeWidth > 0 ? badgeWidth + model.badgeSpacing : 0), 0)
      titleLabel.frame = CGRect(x: textX, y: y + (titleHeight - title.height) / 2, width: titleWidth, height: title.height)
      if let badge = model.badgeBlock, badgeWidth > 0 {
        let badgeHeight = badge.height + model.badgePaddingV * 2
        badgeView.frame = CGRect(
          x: textX + titleWidth + model.badgeSpacing,
          y: y + (titleHeight - badgeHeight) / 2,
          width: badgeWidth,
          height: badgeHeight
        )
        badgeView.layer.cornerRadius = model.badgeRadius
        badgeView.layer.cornerCurve = .continuous
        badgeLabel.textAlignment = .center
        badgeLabel.frame = badgeView.bounds.insetBy(dx: min(model.badgePaddingH, badgeWidth / 2), dy: model.badgePaddingV)
      }
      y += titleHeight
    }
    if let subtitle = model.subtitleBlock {
      subtitleLabel.frame = CGRect(
        x: textX,
        y: y + model.subtitleMarginTop,
        width: textWidth,
        height: subtitle.height
      )
    }
  }

  private func layoutMessage(_ model: TiebaSimpleRowModel) {
    let card = model.cardFrame
    let content = model.contentFrame
    let avatar = model.avatarSize
    let avatarFrame = CGRect(x: content.minX, y: content.minY, width: avatar, height: avatar)
    avatarView.frame = avatarFrame
    avatarView.layer.cornerRadius = avatar / 2
    avatarInitialLabel.frame = avatarFrame
    avatarInitialLabel.layer.cornerRadius = avatar / 2

    // 未读红点：行内边距 12 + 头像 40 → 头像右缘 x=52，圆点 8×8 骑右上角
    // （旧实现 unreadDot top 8 / left 48）。
    let dotSide: CGFloat = 8
    unreadDotView.frame = CGRect(
      x: card.minX + model.paddingH + avatar - 4,
      y: card.minY + 8,
      width: dotSide,
      height: dotSide
    )
    unreadDotView.layer.cornerRadius = dotSide / 2

    let bodyX = avatarView.frame.maxX + model.gap
    let bodyWidth = max(content.maxX - bodyX, 0)
    var y = content.minY
    if let title = model.titleBlock {
      var nameWidth = bodyWidth
      if model.typeIconName != nil {
        let iconSize = model.typeIconSize
        typeIconView.frame = CGRect(
          x: content.maxX - iconSize,
          y: y + (title.height - iconSize) / 2,
          width: iconSize,
          height: iconSize
        )
        nameWidth = max(bodyWidth - iconSize - model.headerGap, 0)
      }
      titleLabel.frame = CGRect(x: bodyX, y: y, width: nameWidth, height: title.height)
      y = titleLabel.frame.maxY
    }
    if let contentBlock = model.contentBlock {
      y += model.bodyGap
      subtitleLabel.frame = CGRect(x: bodyX, y: y, width: bodyWidth, height: contentBlock.height)
      y = subtitleLabel.frame.maxY
    }
    if let thread = model.threadBlock {
      y += model.bodyGap
      threadLabel.frame = CGRect(x: bodyX, y: y, width: bodyWidth, height: thread.height)
      y = threadLabel.frame.maxY
    }
    if let time = model.timeBlock {
      y += model.bodyGap
      timeLabel.frame = CGRect(x: bodyX, y: y, width: bodyWidth, height: time.height)
    }
    // 作者点击区 = 头像 + 昵称（旧实现里两个可点容器的并集；点其余部分进帖子）。
    authorHitFrames = model.titleBlock == nil ? [avatarView.frame] : [avatarView.frame, titleLabel.frame]
  }

  private func layoutSection(_ model: TiebaSimpleRowModel) {
    let contentX = model.marginH
    let contentWidth = max(model.containerWidth - model.marginH * 2, 0)
    let lineHeight = max(
      model.titleBlock?.height ?? 0,
      model.sectionDotSize.height,
      model.countChipBlock.map { $0.height + model.countChipPaddingV * 2 } ?? 0
    )
    let dotX = contentX
    let dotY = model.topSpacing + (lineHeight - model.sectionDotSize.height) / 2
    sectionDotView.frame = CGRect(
      x: dotX,
      y: dotY,
      width: model.sectionDotSize.width,
      height: model.sectionDotSize.height
    )
    sectionDotView.layer.cornerRadius = model.sectionDotSize.width / 2

    var chipWidth: CGFloat = 0
    if let chip = model.countChipBlock {
      chipWidth = min(contentWidth * 0.5, chip.singleLineWidth + model.countChipPaddingH * 2)
      let chipHeight = chip.height + model.countChipPaddingV * 2
      countChipView.frame = CGRect(
        x: contentX + contentWidth - chipWidth,
        y: model.topSpacing + (lineHeight - chipHeight) / 2,
        width: chipWidth,
        height: chipHeight
      )
      countChipView.layer.cornerRadius = model.countChipRadius
      countChipView.layer.cornerCurve = .continuous
      countChipLabel.textAlignment = .center
      countChipLabel.frame = countChipView.bounds.insetBy(dx: min(model.countChipPaddingH, chipWidth / 2), dy: model.countChipPaddingV)
    }
    if let title = model.titleBlock {
      let titleX = dotX + model.sectionDotSize.width + model.sectionDotSpacing
      let titleWidth = max(
        contentX + contentWidth - titleX - (chipWidth > 0 ? chipWidth + 8 : 0),
        0
      )
      titleLabel.frame = CGRect(
        x: titleX,
        y: model.topSpacing + (lineHeight - title.height) / 2,
        width: titleWidth,
        height: title.height
      )
    }
  }

  private func layoutSummary(_ model: TiebaSimpleRowModel) {
    let content = model.contentFrame
    let box = model.iconBoxSize
    let boxFrame = CGRect(
      x: content.minX,
      y: content.midY - box / 2,
      width: box,
      height: box
    )
    iconBoxView.frame = boxFrame
    iconBoxView.layer.cornerRadius = model.iconBoxRadius
    iconBoxView.layer.cornerCurve = .continuous
    let iconSide = max(model.iconSize, 1)
    iconView.frame = CGRect(
      x: (box - iconSide) / 2,
      y: (box - iconSide) / 2,
      width: iconSide,
      height: iconSide
    )

    let textX = boxFrame.maxX + model.gap
    let textWidth = max(content.maxX - textX, 0)
    let titleHeight = model.titleBlock?.height ?? 0
    let subtitleHeight = model.subtitleBlock.map { model.subtitleMarginTop + $0.height } ?? 0
    var y = content.midY - (titleHeight + subtitleHeight) / 2
    if let title = model.titleBlock {
      titleLabel.frame = CGRect(x: textX, y: y, width: textWidth, height: title.height)
      y = titleLabel.frame.maxY
    }
    if let subtitle = model.subtitleBlock {
      subtitleLabel.frame = CGRect(
        x: textX,
        y: y + model.subtitleMarginTop,
        width: textWidth,
        height: subtitle.height
      )
    }
  }
}
