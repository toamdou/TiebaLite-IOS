import JXPagingView
import UIKit

// MARK: - 板块子页列表（F-A：JXPagingView 的横向子页）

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

  /// 列表事件（行点击、菜单、触底、刷新请求……）按板块下标转发。
  var onListEvent: ((Int, TiebaKindListEvent) -> Void)?
  /// 纵向滚动（FAB 显隐、触顶回弹、页头拉回都靠它）。
  var onScroll: ((Int, UIScrollView) -> Void)?
  /// 板块已经出现在可视区（横滑落位/程序化切换时触发）：VC 用来同步吸顶栏与首次加载。
  var onDidAppear: ((Int) -> Void)?
  /// 列表在顶部继续下拉（JXPagingView 收拢页头后，列表自身仍会回弹）：
  /// 交给 VC 把 mainTableView 往 0 搬，恢复吧头。
  var onOverscrollTop: ((Int, UIScrollView) -> Void)?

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
    content.horizontalInset = 0
    content.entranceAnimationEnabled = false
    stateView.translatesAutoresizingMaskIntoConstraints = false
    stateView.isHidden = true
    stateView.backgroundColor = TiebaListAppearance.pageBackground
    stateView.skeletonVariant = .thread
    stateView.skeletonCount = 6
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 0, bottom: 24, right: 0)
    addSubview(stateView)
    NSLayoutConstraint.activate([
      stateView.leadingAnchor.constraint(equalTo: leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: trailingAnchor),
      stateView.topAnchor.constraint(equalTo: topAnchor),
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
  }

  func listWillDisappear() {}

  func listDidDisappear() {}
}
