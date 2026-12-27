import JXPagingView
import UIKit

// MARK: - 板块子页列表（F-A：JXPagingView 的横向子页）

/// 置顶随板块列表滚走，展开状态由每个板块单独持有。
@MainActor
final class TiebaForumPinnedSectionHeaderView: UIView, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?
  var onOpen: ((TiebaTypedFeedItem) -> Void)?
  var onResize: (() -> Void)?
  private var items: [TiebaTypedFeedItem] = []
  private var expanded = false
  private var rows: [UIButton] = []
  private let toggle = UIButton(type: .system)
  private var palette: TiebaSimpleRowPalette = .default
  private var font: UIFont { TiebaSimpleText.font(size: 15, weight: .medium) }
  private var rowHeight: CGFloat { max(44, ceil(font.lineHeight) + 16) }
  private var visibleCount: Int { expanded ? items.count : min(1, items.count) }

  override init(frame: CGRect) {
    super.init(frame: frame)
    toggle.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.expanded.toggle()
      self.refresh()
      self.onResize?()
    }, for: .touchUpInside)
    addSubview(toggle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func update(_ items: [TiebaTypedFeedItem]) {
    let oldCount = visibleCount
    self.items = items
    if items.count < 2 { expanded = false }
    while rows.count > items.count { rows.removeLast().removeFromSuperview() }
    while rows.count < items.count {
      let index = rows.count
      let button = UIButton(type: .system)
      button.contentHorizontalAlignment = .leading
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.addAction(UIAction { [weak self] _ in
        guard let self, self.items.indices.contains(index) else { return }
        self.onOpen?(self.items[index])
      }, for: .touchUpInside)
      addSubview(button)
      rows.append(button)
    }
    refresh()
    if visibleCount != oldCount { onResize?() }
  }

  func applyPalette(_ palette: TiebaSimpleRowPalette) {
    self.palette = palette
    refresh()
  }

  private func refresh() {
    toggle.isHidden = items.count < 2
    toggle.tintColor = TiebaAccessibleColors.metadata
    toggle.setImage(UIImage(systemName: expanded ? "chevron.up" : "chevron.down"), for: .normal)
    toggle.accessibilityLabel = expanded ? "收起置顶帖" : "展开全部 \(items.count) 条置顶帖"
    let titleFont = font
    for (index, button) in rows.enumerated() {
      button.isHidden = index >= visibleCount
      let item = items[index]
      let text = [item.title, item.abstractText, "查看帖子"]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "查看帖子"
      let title = text.components(separatedBy: .newlines).joined(separator: " ")
      button.tintColor = .systemOrange
      button.setImage(UIImage(systemName: "pin.fill", withConfiguration: UIImage.SymbolConfiguration(
        pointSize: min(titleFont.pointSize, 20), weight: .medium)), for: .normal)
      let label = NSMutableAttributedString(string: " 置顶  ", attributes: [
        .foregroundColor: TiebaAccessibleColors.metadata, .font: titleFont,
      ])
      label.append(NSAttributedString(string: title, attributes: [
        .foregroundColor: palette.base.text, .font: titleFont,
      ]))
      button.setAttributedTitle(label, for: .normal)
      button.accessibilityLabel = "置顶，\(title)"
    }
    setNeedsLayout()
  }

  func headerHeight(forWidth width: CGFloat) -> CGFloat { CGFloat(visibleCount) * rowHeight }

  override func layoutSubviews() {
    super.layoutSubviews()
    let height = rowHeight
    let inset = TiebaDesignSystem.Space.m
    toggle.frame = CGRect(x: bounds.width - inset - 36, y: 0, width: 44, height: height)
    for (index, button) in rows.prefix(visibleCount).enumerated() {
      let trailing = index == 0 && !toggle.isHidden ? toggle.frame.minX : bounds.width - inset
      button.frame = CGRect(x: inset, y: CGFloat(index) * height, width: max(0, trailing - inset), height: height)
    }
  }
}

/// 一个板块子页 = 现有 `TiebaKindListContentView` 的薄包装。
///
/// 职责只有四件：
/// 1. 实现 `JXPagingViewListViewDelegate`，把 `TiebaKindListContentView` 内层的
///    collection view 交给 JXPagingView 做纵向手势联动；
/// 2. 把列表事件/滚动回调按板块下标转发给吧页 VC；
/// 3. 横滑落位（`listDidAppear`）时通知 VC 同步吸顶栏选中态与顶部页头；
/// 4. 触顶继续下拉的手势（JXPagingView 原生只处理列表向下滚，不处理列表回拉）交给 VC。
///
/// 列表渲染、行测量、分页页键全部复用 `TiebaKindListContentView`，本文件不允许
/// 出现任何行构造/布局逻辑（避免与吧页主列表出现两份实现）。
@MainActor
final class TiebaForumBoardListView: UIView, JXPagingViewListViewDelegate {
  /// 板块下标（与 `TiebaForumViewController.currentTab` 同一口径）。
  let boardIndex: Int

  /// 复用既有列表视图：行渲染/页键/页头/下拉刷新都在里面。
  let content: TiebaKindListContentView
  /// 该板块自己的骨架/空态/错误重试覆盖层（分页就绪后不再用全屏 stateView）。
  let stateView = TiebaStateContentView()
  /// 置顶区（复用同一实例，避免反复重建滚动头）。
  let pinnedHeader = TiebaForumPinnedSectionHeaderView()

  /// 列表事件（行点击、菜单、触底、刷新请求……）按板块下标转发。
  var onListEvent: ((Int, TiebaKindListEvent) -> Void)?
  /// 纵向滚动（FAB 显隐、触顶回弹、页头拉回都靠它）。
  var onScroll: ((Int, UIScrollView) -> Void)?
  /// 板块已经出现在可视区（横滑落位/程序化切换时触发）：VC 用来同步吸顶栏与首次加载。
  var onDidAppear: ((Int) -> Void)?
  var isHeaderExpanded: (() -> Bool)?

  // 分页器初装或重测时可能把子列表偏移恢复为零。吧头尚未收拢时子列表必须停在自己的静止位。
  func alignBelowBoardsBar() {
    let scroll = content.collectionView
    guard window != nil, scroll.bounds.height > 0, contentTopInset > 0,
      !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating,
      scroll.refreshControl?.isRefreshing != true, isHeaderExpanded?() == true else { return }
    let top = -scroll.adjustedContentInset.top
    guard scroll.contentOffset.y > top + 0.5 else { return }
    content.withoutScrollCallbacks {
      scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: top), animated: false)
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    alignBelowBoardsBar()
  }
  /// 列表在顶部继续下拉（JXPagingView 收拢页头后，列表自身仍会回弹）：
  /// 交给 VC 把 mainTableView 往 0 搬，恢复吧头。
  var onOverscrollTop: ((Int, UIScrollView) -> Void)?
  /// 列表内容区顶部让位（安全区顶 + 吸顶板块栏高度）；状态覆盖层同样从栏下开始。
  var contentTopInset: CGFloat = 0 {
    didSet {
      guard abs(contentTopInset - oldValue) > 0.5 else { return }
      stateViewTopConstraint?.constant = contentTopInset
    }
  }
  private var stateViewTopConstraint: NSLayoutConstraint?

  /// JXPagingView 在 `pagingView(_:initListAtIndex:)` 里注入的滚动回调。
  private var listScrollCallback: ((UIScrollView) -> Void)?
  /// 内层 collection view 缓存（listScrollView 会被 JXPagingView 高频调用）。
  private var cachedScrollView: UIScrollView?

  init(boardIndex: Int) {
    self.boardIndex = boardIndex
    self.content = TiebaKindListContentView()
    super.init(frame: .zero)
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: leadingAnchor),
      content.trailingAnchor.constraint(equalTo: trailingAnchor),
      content.topAnchor.constraint(equalTo: topAnchor),
      content.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    content.preservesTopOnHeaderInsertion = true
    pinnedHeader.onResize = { [weak self] in
      guard let self, self.content.customHeaderView === self.pinnedHeader else { return }
      self.content.invalidateHeaderHeightPreservingAnchor()
    }
    content.horizontalInset = 0
    content.entranceAnimationEnabled = false
    stateView.translatesAutoresizingMaskIntoConstraints = false
    stateView.isHidden = true
    stateView.backgroundColor = TiebaForumSurface.pageBackground
    stateView.skeletonVariant = .forumBoard
    stateView.skeletonCount = 1
    stateView.skeletonInsets = .zero
    addSubview(stateView)
    let stateTop = stateView.topAnchor.constraint(equalTo: topAnchor)
    stateViewTopConstraint = stateTop
    NSLayoutConstraint.activate([
      stateView.leadingAnchor.constraint(equalTo: leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: trailingAnchor),
      stateTop,
      stateView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    content.onListEvent = { [weak self] event in
      guard let self else { return }
      self.onListEvent?(self.boardIndex, event)
    }
    content.onScroll = { [weak self] scrollView in
      guard let self else { return }
      self.onScroll?(self.boardIndex, scrollView)
      self.listScrollCallback?(scrollView)
      let minY = -scrollView.adjustedContentInset.top
      if scrollView.isDragging, scrollView.contentOffset.y < minY - 1 {
        self.onOverscrollTop?(self.boardIndex, scrollView)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func syncPinnedHeader(_ items: [TiebaTypedFeedItem]) {
    if items.isEmpty {
      content.customHeaderView = nil
      pinnedHeader.update([])
      return
    }
    pinnedHeader.update(items)
    if content.customHeaderView !== pinnedHeader {
      content.customHeaderView = pinnedHeader
      content.invalidateHeaderHeightPreservingAnchor()
      alignBelowBoardsBar()
    }
  }

  // MARK: - 列表外壳接口

  func scrollToTop(animated: Bool) {
    content.scrollToTop(animated: animated)
  }

  func endRefreshing() {
    content.endRefreshing()
  }

  /// 内层 collection view（JXPagingView 需要它做纵向滚动接管）。
  func scrollView() -> UIScrollView {
    if let cachedScrollView { return cachedScrollView }
    // 列表尚未完成布局时的兜底（正常不会走到：ContentView init 即挂 collection）。
    let found = findScrollView(in: content) ?? UIScrollView()
    cachedScrollView = found
    return found
  }

  private func findScrollView(in root: UIView) -> UIScrollView? {
    if let scrollView = root as? UIScrollView { return scrollView }
    for subview in root.subviews {
      if let found = findScrollView(in: subview) { return found }
    }
    return nil
  }

  // MARK: - JXPagingViewListViewDelegate

  func listView() -> UIView { self }

  func listScrollView() -> UIScrollView { scrollView() }

  func listViewDidScrollCallback(callback: @escaping (UIScrollView) -> Void) {
    listScrollCallback = callback
  }

  func listScrollViewWillResetContentOffset() {
    // JXPagingView 把子列表滚回顶部时（页头展开态）：只重置偏移，不清数据。
  }

  func listWillAppear() {
    // 首次创建 / 横滑将出现：不主动加载，由 onDidAppear 统一触发（避免拖动中途发请求）。
  }

  func listDidAppear() {
    onDidAppear?(boardIndex)
    alignBelowBoardsBar()
  }

  func listWillDisappear() {}

  func listDidDisappear() {}
}
