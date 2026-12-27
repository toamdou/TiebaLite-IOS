// TiebaLite — 通用行列表（TiebaKindListView）
//
// 行宽契约 = TiebaLayout.quantize(列表宽 - 2×horizontalInset)，行种类路由见 TiebaKindRowPages。

import os
import UIKit
import Nuke

/// 通用行列表的实体：UICollectionView + TiebaRowListLayout（拉取式，
/// 帧由测量缓存逐个给出）+ DiffableDataSource。事件经 `onListEvent` 闭包外传。
public final class TiebaKindListContentView: UIView {
  var presentationSequence: UInt64 = 0
  /// 帧高无源等"本该不可能"的诊断出口。**刻意不用 assertionFailure**：默认构建是
  /// Debug（.bazelrc: build --compilation_mode=dbg），断言在这类包里 = 用户闪退；
  /// 触发条件（页记录/度量被整页 LRU 挤掉、宿主已离窗的那一拍）恰好落在"返回上一级"。
  static let log = Logger(subsystem: "com.tiebalite.app", category: "listkit")

  // MARK: 接口（纯 Swift）

  /// 事件出口（TiebaKindListEvent；页面按 case 模式匹配）。
  /// internal：事件枚举只在模块内使用。
  var onListEvent: ((TiebaKindListEvent) -> Void)?

  /// post 行的语义动作出口（原生页面用；与 onListEvent 并存，互不影响）。
  /// internal：TiebaPostRowEvent 只在模块内使用。
  var onPostEvent: ((_ index: Int, _ event: TiebaPostRowEvent) -> Void)?

  /// 连续滚动回调（浮动栏自动隐藏用；不对每一次滚动做任何计算）。
  public var onScroll: ((UIScrollView) -> Void)?

  /// 减速开始**之前**改写落点（移植自上游 submodules/ScrollComponent/Sources/ScrollComponent.swift:100-105
  /// 的 contentOffsetWillCommit —— 上游把 scrollViewWillEndDragging 的 targetContentOffset 直接透出）。
  /// 落点在提交前就改掉，而不是"先滑过去再跳回来"；惯性滚动的目标因此可以被外部对齐。
  /// [移植] 上游只透出指针：调用方要判"落点是否已在顶部"必须知道 adjustedContentInset，
  /// 而它只有滚动视图自己知道，故这里把 scrollView 一并给出（唯一一处签名扩展）。
  public var contentOffsetWillCommit: ((_ scrollView: UIScrollView, _ target: inout CGPoint) -> Void)?

  /// 程序自己改 contentOffset / contentSize 期间掐掉 didScroll 回调
  /// （上游 :127-131 的 ignoreDidScroll 护栏）。不掐会自激：程序性滚动 → didScroll →
  /// 回调里改状态或再改内容 → 又触发滚动；本仓的 onScroll（浮动栏）/ reachEnd / 甩动闸门
  /// 都在 didScroll 里，程序性滚动不该惊动它们。
  var ignoreDidScroll = false

  public internal(set) var pageKey: String = ""

  /// 缺页自愈出口（由 TiebaRowPageDriver 注册）：当前页在共享存储里已不存在
  ///（被别的屏的整页 LRU 挤掉）时回调一次，宿主用同一页键重推即可恢复。
  /// 没有它时这条路是**静默留白**——行内容查不到就不配置、cell 保持清空态，
  /// 用户看到的就是"列表突然一片空白"（机制见 TiebaRowPagePins）。
  var onPageDataMissing: (() -> Void)?
  var pendingReveal: (() -> Void)?
  /// 自愈通知节流：一屏几十行同时发现缺页只通知一次；反复失败则退避（见
  /// TiebaAdaptiveThrottle），离屏时直接按最大间隔合并。
  var pageMissingThrottle = TiebaAdaptiveThrottle()

  /// 曾上过屏：首屏加载早于挂窗（那时 window == nil），降档判据要靠它把"还没上屏"
  /// 和"已被盖住/离屏"分开——前者正是用户正等的那一屏，不能降。
  var hasBeenOnScreen = false

  /// 滚动头 spec（TiebaKindListHeaderFactory 的输入；nil = 无页头）。
  /// 内容等值时忽略（旧布局系统每次 commit 都可能是新字典，不能按引用重建视图）。
  public var headerSpec: [String: Any]? {
    didSet {
      guard !TiebaKindListContentView.specEquals(headerSpec, oldValue) else { return }
      // 用户主页头支持原地更新（applySpec 已处理选中段/统计），切 tab 不再销毁重建
      // 30+ 子视图/约束与头像请求；其余页头类型仍走重建。
      if let header = headerContentView as? TiebaUserProfileHeaderView,
        let newSpec = headerSpec,
        let oldKind = oldValue.flatMap({ TiebaSimpleRowParser.string($0["kind"]) }),
        let newKind = TiebaSimpleRowParser.string(newSpec["kind"]),
        oldKind == "userProfile", newKind == "userProfile"
      {
        header.updateSpec(newSpec)
        headerHeightCache = nil
        geometryInvalidations.invalidate()
        updateVisibleHeader()
        return
      }
      rebuildHeader()
    }
  }

  /// 首屏异步补入页头时，以列表顶端为锚点，避免首行位置补偿把页头推入吸顶栏。
  var preservesTopOnHeaderInsertion = false

  /// 自定义滚动头（如楼中楼父楼）：优先级高于 headerSpec，随列表内容一起滚动。
  var customHeaderView: (any TiebaKindListHeaderView)? {
    didSet {
      guard (oldValue as AnyObject?) !== (customHeaderView as AnyObject?) else { return }
      rebuildHeader()
    }
  }

  /// 页脚从 0 增高后待补偿的滚动量（原本贴底时让 spinner 进入视口；滚动中延到停稳）。
  var pendingFooterRevealDelta: CGFloat = 0

  public var footerState: TiebaKindFooterState = .hidden {
    didSet {
      guard footerState != oldValue else { return }
      let oldHeight = TiebaKindFooterView.height(for: oldValue)
      let newHeight = TiebaKindFooterView.height(for: footerState)
      // footer 长在末行下方：停下/停在旧底部时只涨 contentSize，新页脚会落在视口外
      // （spinner 永远看不见）。先记下变更前是否贴底，布局后把 offset 抬同样高度。
      let adjusted = collectionView.adjustedContentInset
      let viewportBottom = collectionView.contentOffset.y + collectionView.bounds.height
      // 短内容页（内容 + 上下内白仍不足一屏）在顶部时也满足「贴底」几何式：
      // 页脚从 0 长出来绝不能把 contentOffset 抬高，否则会把页头/首行顶进导航栏。
      let contentFitsViewport =
        collectionView.contentSize.height + adjusted.top + adjusted.bottom
        <= collectionView.bounds.height + 0.5
      let wasAtBottom =
        collectionView.bounds.height > 0
        && !contentFitsViewport
        && viewportBottom >= collectionView.contentSize.height
          + adjusted.bottom - 1
      reachEndGateDirty = true
      // 页脚高是在布局趟现取的（makeGeometry → footerHeight）。只即时失效页脚 +
      // 标脏布局（由 UIKit 在本轮 commit 前布局）；不重算行几何、不在此同步
      // layoutIfNeeded（本回调链可能来自 willDisplay/layout，重入布局会乱）。
      if let layout = collectionView.collectionViewLayout as? TiebaRowListLayout {
        layout.invalidateFooter()
        collectionView.setNeedsLayout()
      } else {
        geometryInvalidations.invalidate()
      }
      if newHeight > oldHeight, wasAtBottom {
        let delta = newHeight - oldHeight
        if isTouchInteractionActive {
          pendingFooterRevealDelta += delta
        } else {
          DispatchQueue.main.async { [weak self] in
            guard let self, self.footerState != .hidden else { return }
            if self.isTouchInteractionActive {
              self.pendingFooterRevealDelta += delta
            } else {
              self.pendingFooterRevealDelta += delta
              self.revealPendingFooterIfNeeded()
            }
          }
        }
      } else if newHeight < oldHeight || newHeight == 0 {
        pendingFooterRevealDelta = 0
      }
      updateVisibleFooter()
    }
  }

  /// 仅明确标记的冷加载首批允许同步淡入。
  public var entranceAnimationEnabled: Bool = true

  /// 页面底覆盖：nil = 默认沿用 `TiebaListAppearance`（向后兼容，行为不变）。
  /// 连续阅读面列表（推荐/关注/搜索）由页面设为与 `forumStyle` 行一致的页面底，
  /// 让容器/滚动回弹底与行底色同色，不受卡片/扁平档切换影响。
  public var pageBackgroundOverride: UIColor? {
    didSet {
      guard pageBackgroundOverride != oldValue else { return }
      applyFlatSurface()
    }
  }

  /// 简单行底部分割线（默认 false = 存量列表不变；搜索页贴吧/用户结果开启，
  /// 与帖子 forumStyle 行的细线节奏一致）。
  public var showsSimpleRowHairlines: Bool = false {
    didSet {
      guard showsSimpleRowHairlines != oldValue else { return }
      for case let cell as TiebaKindListViewCell in collectionView.visibleCells {
        cell.applyShowsBottomHairline(showsSimpleRowHairlines)
      }
    }
  }

  /// 内缩下限（调用方声明值；生效值见 horizontalInset 的 getter）。
  var declaredHorizontalInset: CGFloat = 0

  /// 行间距（ItemSeparatorComponent 的原生等价：加在非末行高度里）。
  public var separatorHeight: CGFloat = 0 {
    didSet {
      guard separatorHeight != oldValue else { return }
      // 帧高缓存必须**同步**作废（同一 runloop 内紧接着就可能有人读 frameHeights）；
      // 只有布局失效入队。
      frameHeightCache = nil
      geometryInvalidations.invalidate()
    }
  }

  /// 触底阈值（视口高的比例；距内容底 < 阈值×视口高即发 reachEnd）。
  public var reachEndThreshold: CGFloat = 0.3 {
    didSet { reachEndGateDirty = true }
  }

  /// 顶部内容内白（对齐旧实现的 contentContainerStyle.paddingTop）。
  /// ⚠️ 这是**内容内白**（加在内容顶端之上、可随滚动滑出），不是
  /// collectionView.contentInset.top：后者会把系统 UIRefreshControl 的静止位
  /// 一起推下去（要拉 74pt 才看得见 spinner），与旧实现的 paddingTop 语义不同。
  /// 有页头时它落在页头之上（旧实现的 paddingTop 也在页头之上）。
  public var contentInsetTop: CGFloat = 0 {
    didSet {
      guard contentInsetTop != oldValue else { return }
      // 两份缓存作废与 contentInset 写入都同步做（是后续读的输入，不依赖失效）；
      // 只有布局失效入队。
      // 静止位一致性（issue #15）：改 contentInset.top **不会**移动内容，内容的
      // 屏幕位置只由 contentOffset 决定。列表停在顶部时静止位是
      // contentOffset = -adjustedContentInset.top；若这次内白变化时仍在顶部
      //（例如楼中楼页 safeAreaInsets/父楼高度在首帧之后才变成最终值），必须把
      // contentOffset 重新锚到新的静止位，否则内容会相对视口上移一段、首条回复
      // 被固定在顶部的父楼盖住。
      let wasAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 0.5
      let anchor = wasAtTop ? nil : scrollAnchorSnapshot()
      headerHeightCache = nil
      applyContentInset()
      if wasAtTop {
        withoutScrollCallbacks {
          collectionView.setContentOffset(
            CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
            animated: false
          )
        }
      } else if let anchor {
        restoreScrollAnchor(anchor)
      }
      geometryInvalidations.invalidate()
      updateVisibleHeader()
    }
  }

  /// 底部内容内缩（对齐 contentContainerStyle.paddingBottom）：系统标准做法
  /// （contentInset.bottom 扩展可滚动区，与旧实现 paddingBottom 同效）。
  public var contentInsetBottom: CGFloat = 0 {
    didSet {
      guard contentInsetBottom != oldValue else { return }
      applyContentInset()
    }
  }

  /// 拖尾侧滑动作（**系统实现**：trailingSwipeActionsConfigurationForItemAt +
  /// UIContextualAction）。每项 [{ action, title, icon, destructive,
  /// backgroundColor }]；空 = 无侧滑。系统负责手势/物理/揭示动画，点击回调
  /// 经 onListEvent(.swipeAction) 外传，数据变更仍由调用方执行。
  public var swipeActions: [[String: Any]] = []

  public var palette: TiebaSimpleRowPalette = .default {
    didSet {
      guard palette != oldValue else { return }
      refreshControl.tintColor = palette.base.primary
      updateVisibleFooter()
      headerContentView?.applyPalette(palette)
      // 换色会重跑页头的 applySpec（文本/字重可能变），列表侧那份"按宽缓存"必须
      // 一起作废，否则旧高度会把差额分给页头里的某一行（2026-09-17 报的空白）。
      headerHeightCache = nil
      geometryInvalidations.invalidate()
      // 在屏 cell 换色同步做：它是重绘、不是几何，不进事务队。
      for cell in collectionView.visibleCells {
        (cell as? TiebaKindListViewCell)?.applyPalette(palette)
        // 信息流行用 TiebaFeedRowPalette = 本页色板的 base（同一份主题字典
        // 两条视图族各自消费；行视图只重绘、不重测）。
        (cell as? TiebaKindListFeedCell)?.applyPalette(palette.base)
        // 帖子行同样吃 TiebaSimpleRowPalette；运行期换主题必须一起刷，否则留旧色。
        (cell as? TiebaKindListPostCell)?.applyPalette(palette)
      }
    }
  }

  /// 页数据已在度量缓存中（调用方先走 TiebaRowPageDriver / prepareBlocking）。
  /// 换页键 = 整页更换：reload 快照（identifier 全变，diff 无意义）；同页仅行数
  /// 变化走 diff 保滚动位。
  /// - Parameter identities: 每行的**内容身份**（`TiebaRowDiff.Entry.Identity`，与 `pageKey` 同序）。
  ///   传空数组 = 该页没有内容身份（帖子页等"整页重发"的路径）→ 退化为位置身份，
  ///   行为与改动前完全一致。信息流行由 `TiebaRowPageDriver` 传入真实身份，
  ///   从而让 diffable 按内容增量更新，而不是全量重配可见行。
  /// 当前页的**页记录对象**（种类 + 族内下标 + 行数），由本列表自己持有。
  ///
  /// [精简] 新增：页记录原来只存在共享存储（TiebaKindRowPages，整页 LRU(8)）里，
  /// 别的屏（典型是帖子页每加载一页就 publish 一条）插几页就会把「用户正在看的这一页」
  /// 挤掉 —— 行种类退化成 .simple、行数查成 0，于是走缺页自愈重推。列表自持之后，
  /// 共享存储的时效不再决定本列表能不能画（这是 pin 之外零成本的第二道保险）：
  /// 页记录很小（每行 kinds + 三个族内下标），每屏一份。
  /// `setPage` 时取一次；发布晚到（记录还没落地）时为 nil，由 reapplyPageIfNeeded 补取。
  var currentPage: TiebaKindRowPage?

  /// 当前页每行的内容身份（与 `setPage` 传入的一致）。
  /// 
  /// [采用] 必须缓存：`reapplyPageIfNeeded()`（几何变化后的补失效）也要重发同一份身份，
  /// 否则那条路径会悄悄退回位置身份 —— 内容更新就又会走"全量重配"，把本改动的好处吃掉一半。
  var currentIdentities: [TiebaRowDiff.Entry.Identity] = []

  /// 可见行缺模型登记键 =（页键, 内容身份）：不使用行下标，diffable 增删/裁剪后
  /// 不会把旧下标误认成新行。`setPage` 同页身份全等会提前返回，因此必须在返回前
  /// 按这份登记精确重配缺模型行（见 recoverMissingVisibleRowsIfNeeded）。
  var nearbyModelTask: Task<Void, Never>?
  let pinOwner = UUID()
  var pinnedPage = ""
  var dragGeneration: UInt64 = 0
  var anchorSequence: UInt64 = 0
  var restoredAnchorSequence: UInt64 = 0

  struct MissingRowKey: Hashable {
    let width: CGFloat
    let pageKey: String
    let identity: TiebaRowDiff.Entry.Identity
  }

  /// 当前可见/刚配置过但拿不到模型（或 apply 失败）的行。成功配置即移除；
  /// 换页/裁剪后按当前快照身份集裁剪。
  var missingVisibleRowKeys: Set<MissingRowKey> = []

  /// 缺行恢复正在 apply 快照：防止重入（同步 onPageDataMissing → setPage）造成循环。
  var isRecoveringMissingRows = false

  /// 上次让可见行按当前宽度重配时用的**行宽**（量化值）—— N2 的"宽度代次"。
  /// 行字典里没有容器宽度，换宽后整行指纹逐行不变，只能靠它把"宽度变了"和"内容没变"区分开。
  var lastReconfiguredWidth: CGFloat = 0

  /// 同页内容重推走行级失效的变更行数上限：再多就整表重建（主线程同步补测 N 行的代价
  /// 一旦超过整表重建就不划算）。
  static let maxPreciseInvalidationRows = 4

  /// 程序化滚动（scrollToTop / setContentOffset(animated:)）落位回调：
  /// 宿主用它做"回顶后刷新/收尾"，替代等待固定时长（动画结束才回）。
  var onScrollAnimationEnd: (() -> Void)?

  // MARK: 状态

  var itemCount = 0
  var reachEndArmed = true
  var lastVisibleRange: (start: Int, end: Int)?
  var visibleRangeUpdateScheduled = false
  private var lastLaidOutSize: CGSize = .zero
  var entrancePending = false
  var entrancePlayed = false
  /// 整页帧高缓存：key =（pageKey, itemWidth, 行数）。布局输入不变时（页脚/主题/
  /// contentInset 变化都会 invalidateLayout）复用，不再逐行查度量（每行 2 次锁）。
  ///
  /// [精简] 评估后**保留**：它是本列表对"布局输入"的备忘，不是淘汰补偿 —— 删了它，每次
  /// 几何失效（页脚态/主题/contentInset/页头重建）都要 O(行数) 次加锁查询 + 逐行权威性判断，
  /// 而这些事件照样频繁。它会重算的唯一入口是 setPage（换页/重推）与布局失效，
  /// 即"度量变了"一定会走到，不会留下过期帧高。
  /// 帧高缓存 + **权威位图**（每行高度是不是当前宽度下的实测值）：可见窗口移到还没补测的
  /// 行上时缓存不再复用，否则那些行会一直顶着上一宽度的高度（N3）。
  var frameHeightCache: (pageKey: String, width: CGFloat, heights: [CGFloat], authoritative: [Bool])?
  weak var visibleFooterView: TiebaKindFooterView?
  weak var visibleHeaderHostView: TiebaKindListHeaderHostView?
  /// 当前页头视图（headerSpec 造出；nil = 无页头）。
  var headerContentView: (any TiebaKindListHeaderView)?
  /// 页头总高缓存（(列表宽) → contentInsetTop + 页头自适应高）。
  var headerHeightCache: (width: CGFloat, height: CGFloat)?
  var isBrowserPresented = false
  let refreshControl = UIRefreshControl()

  let prefetcher = TiebaNuke.makePrefetcher()

  /// 甩动闸门：**高速甩动**期间暂停/停止预取（P0-1；见 isScrollInteractionActive / setFlinging）。
  /// 同时把同一判定转给位图烘焙器（TiebaFeedBitmapBaker.setFlingsPaused）：预热暂缓、
  /// 可见 cell 的烘焙不受影响。列表的 isFlinging 是唯一真源，其它闸门只做转发。
  var isFlinging = false
  /// 判定"甩起来了"的竖直速度阈值（pt/s）。取高值：正常拖动/慢滑不受影响，
  /// 只有真甩动（每秒掠过好几行）才闸。
  static let flingVelocityThreshold: CGFloat = 2500
  var lastOnScrollOffsetY: CGFloat?

  var lastScrollSampleTime: CFTimeInterval = 0
  var lastScrollSampleOffsetY: CGFloat = 0
  var smoothedScrollVelocityY: CGFloat = 0
  var lastFlingEvaluationTime: CFTimeInterval = 0
  var lastGateDragging = false
  var lastGateDecelerating = false

  struct ReachEndGate {
    let triggerOffsetY: CGFloat
  }

  var reachEndGate: ReachEndGate?
  var reachEndGateDirty = true
  var deferredGeometryInvalidationPending = false
  var deferredGeometryNeedsRebuild = false
  var scrollSettleWorkScheduled = false
  var needsPostScrollVisibleRemeasure = false

  static let maxDeferredPrefetchRows = 24
  static let maxSettledPrefetchRows = 10
  static let maxImagePrefetchRequests = 32
  static let maxBitmapPrewarmRows = 16
  /// 04-11：视口外软预载窗口（知识库是 500pt）。取的是**滚动方向前方**这一段，
  /// 不是「已经可见的那些行」—— 后者永远发生在「已经看见」之后，等于没有提前量。
  static let aheadPrewarmLookahead: CGFloat = 500
  /// 前方预烘的节流间隔：0.1s。甩动一屏约 0.3s，这个粒度够追得上，又不会每帧都算布局。
  static let aheadPrewarmInterval: CFTimeInterval = 0.1
  var lastAheadPrewarmTime: CFTimeInterval = 0
  var deferredPrefetchIndexes: Set<Int> = []
  var prefetchFlushScheduled = false

  // MARK: 几何失效事务队

  /// 几何失效事务队：同一次 runloop 内的 N 处失效请求合并成 1 次真失效。
  /// 入口共 10 处（footerState / horizontalInset / separatorHeight / contentInsetTop /
  /// palette / setPage×3 / layoutSubviews / rebuildHeader）；设计与选型见
  /// TiebaGeometryInvalidationQueue 的头注。
  lazy var geometryInvalidations: TiebaGeometryInvalidationQueue = {
    let queue = TiebaGeometryInvalidationQueue(
      apply: { [weak self] rebuild in
        guard let self else { return }
        self.runOrDeferGeometryInvalidation(rebuild: rebuild) {
          self.applyGeometryInvalidation(rebuild: rebuild)
        }
      }
    )
    // 行级通道：队列把本次合并窗口里的点名行交过来；滚动中同样顺延到停稳后整表失效
    // （滚动期整页 TextKit 补测会掉帧，且滚停时几何本来就要重算）。
    queue.applyItems = { [weak self] indexPaths, rebuild in
      guard let self else { return }
      self.runOrDeferGeometryInvalidation(rebuild: rebuild) {
        self.applyGeometryInvalidation(items: indexPaths, rebuild: rebuild)
      }
    }
    return queue
  }()

  /// debug：真正执行过的几何失效次数（一次数据变更应当只 +1——验证"收成一条队"）。
  var geometryInvalidationCount = 0
  // MARK: 子视图

  lazy var collectionView: UICollectionView = {
    let view = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    view.backgroundColor = .clear
    view.isOpaque = false
    view.alwaysBounceVertical = true
    view.decelerationRate = .normal
    view.showsVerticalScrollIndicator = true
    view.contentInsetAdjustmentBehavior = .never
    view.allowsSelection = false
    view.register(
      TiebaKindFooterView.self,
      forSupplementaryViewOfKind: TiebaKindFooterView.elementKind,
      withReuseIdentifier: TiebaKindFooterView.reuseIdentifier
    )
    view.register(
      TiebaKindListHeaderHostView.self,
      forSupplementaryViewOfKind: TiebaKindListHeaderHostView.elementKind,
      withReuseIdentifier: TiebaKindListHeaderHostView.reuseIdentifier
    )
    return view
  }()

  lazy var dataSource: UICollectionViewDiffableDataSource<Int, TiebaKindItem> = {
    let source = UICollectionViewDiffableDataSource<Int, TiebaKindItem>(
      collectionView: collectionView
    ) { [weak self] collectionView, indexPath, item in
      // weak 而不是 unowned：本闭包由 UIKit 侧（dataSource/collectionView）持有并调用，
      // 调用时点不由本仓控制（pop 转场中的布局趟、预取趟、reloadData…）。宿主已开始析构时
      // unowned 直接 SIGTRAP（"Attempted to read an unowned reference…"），weak 只是这一行
      // 不产出 cell，下一次布局趟自然会补上 —— 用户看到的是 0 影响，不是闪退。
      guard let self else { return nil }
      // [精简] 原「页记录被整页 LRU 挤掉 → 请宿主重推」的探测点已删除：页记录由本列表自持（currentPage），
      // 能不能画只取决于本页记录里有没有这一行；真正的度量缺失由各 cell 注册里的模型查询兜底。
      // 行种类分派：页记录说这一行是哪一族（缺省/未知 = simple，与旧页兼容）。
      switch self.kind(at: item.index, pageKey: item.pageKey) {
      case .feed:
        return collectionView.dequeueConfiguredReusableCell(
          using: self.feedCellRegistration,
          for: indexPath,
          item: item
        )
      case .post:
        return collectionView.dequeueConfiguredReusableCell(
          using: self.postCellRegistration,
          for: indexPath,
          item: item
        )
      case .simple, .none:
        return collectionView.dequeueConfiguredReusableCell(
          using: self.simpleCellRegistration,
          for: indexPath,
          item: item
        )
      }
    }
    // 补充视图：页头（top boundary item）+ 页脚（bottom boundary item），同一
    // provider 按 kind 分派；页头内容由本视图持有的 headerContentView 提供
    //（一页一个头，不做复用池）。
    source.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
      guard let self else { return nil }
      if kind == TiebaKindListHeaderHostView.elementKind {
        guard let host = collectionView.dequeueReusableSupplementaryView(
          ofKind: kind,
          withReuseIdentifier: TiebaKindListHeaderHostView.reuseIdentifier,
          for: indexPath
        ) as? TiebaKindListHeaderHostView else { return nil }
        host.configure(content: self.headerContentView)
        self.visibleHeaderHostView = host
        return host
      }
      guard kind == TiebaKindFooterView.elementKind else { return nil }
      guard let footer = collectionView.dequeueReusableSupplementaryView(
        ofKind: kind,
        withReuseIdentifier: TiebaKindFooterView.reuseIdentifier,
        for: indexPath
      ) as? TiebaKindFooterView else { return nil }
      footer.configure(state: self.footerState, palette: self.palette) { [weak self] in
        self?.handleFooterTap()
      }
      self.visibleFooterView = footer
      return footer
    }
    return source
  }()

  private lazy var simpleCellRegistration =
    UICollectionView.CellRegistration<TiebaKindListViewCell, TiebaKindItem> {
      [weak self] cell, indexPath, item in
      // 同 dataSource cellProvider：注册闭包由 UIKit 侧持有，宿主析构后仍可能被调一次。
      guard let self else { return }
      Self.prepareCellForReuse(cell)
      cell.onTap = { [weak self, weak cell] point in
        guard let self, let cell,
          let current = self.collectionView.indexPath(for: cell)
        else { return }
        self.handleTap(at: current, point: point)
      }
      cell.applyPalette(self.palette)
      let model = self.simpleModel(at: item.index)
      cell.apply(model: model)
      self.recordBinding(item, cell: cell, success: model != nil)
      cell.applyShowsBottomHairline(self.showsSimpleRowHairlines)
    }

  /// 信息流行 cell（TiebaFeedRowView；行内菜单回传 + 整卡点击上报）。
  private lazy var feedCellRegistration =
    UICollectionView.CellRegistration<TiebaKindListFeedCell, TiebaKindItem> {
      [weak self] cell, indexPath, item in
      guard let self else { return }
      Self.prepareCellForReuse(cell)
      // 回调时按 cell 现查真实下标：同页删除/筛选后 UIKit 会复用原 cell 且不重新
      // 调 provider，捕获的创建期 indexPath 会指向旧行。
      cell.onTap = { [weak self, weak cell] point in
        guard let self, let cell,
          let current = self.collectionView.indexPath(for: cell)
        else { return }
        self.handleTap(at: current, point: point)
      }
      cell.onRowMenuAction = { [weak self, weak cell] action in
        guard let self, let cell,
          let current = self.collectionView.indexPath(for: cell)
        else { return }
        self.handleRowMenuAction(action, at: current)
      }
      cell.onMediaMenuAction = { [weak self, weak cell] mediaIndex, action in
        guard let self, let cell,
          let current = self.collectionView.indexPath(for: cell)
        else { return }
        self.handleMediaMenuAction(action, mediaIndex: mediaIndex, at: current)
      }
      cell.onMediaOpen = { [weak self, weak cell] mediaIndex in
        guard let self, let cell,
          let current = self.collectionView.indexPath(for: cell)
        else { return }
        self.openViewerFromPreview(at: current, mediaIndex: mediaIndex)
      }
      cell.applyPalette(self.palette.base)
      // [精简] 族内下标改从**自持页记录**取（subIndex(at:)）：共享存储的页记录被整页淘汰
      // 不再让这里退化成「取不到下标 → 空行 + 重推」。
      if let sub = self.subIndex(at: item.index), let resolved = self.feedModel(at: item.index) {
        let bound = cell.apply(pageKey: item.pageKey, index: sub, preloadedModel: resolved)
        self.recordBinding(item, cell: cell, success: bound)
      } else {
        cell.clearMissingRow()
        self.recordBinding(item, cell: cell, success: false)
      }
    }

  /// 帖子行 cell（TiebaPostRowView；行内自管交互，cell 只转发事件）。
  private lazy var postCellRegistration =
    UICollectionView.CellRegistration<TiebaKindListPostCell, TiebaKindItem> {
      [weak self] cell, indexPath, item in
      guard let self else { return }
      Self.prepareCellForReuse(cell)
      cell.onPostEvent = { [weak self, weak cell] event in
        guard let self, let cell,
          let current = self.collectionView.indexPath(for: cell)
        else { return }
        self.onPostEvent?(current.item, event)
      }
      cell.applyPalette(self.palette)
      cell.apply(pageKey: item.pageKey, index: item.index)
      // 帖子行取不到模型会直接 isHidden（整行消失，看起来也是"空白"）→ 请宿主重推。
      // ⚠️ 必须走 postModel(at:)（内部过 subIndex），不能拿 item.index 直查度量：
      // 混合 kind 页里 subIndex != index，直查会让"cell 配置的模型"与"行高用的模型"
      // 不是同一行，而且两处各带缺页自愈判定会互相打架；当前只因 post 页一律以纯
      // .post 发布（subIndex == index）才没出事——那是隐含契约，不是保证。
      self.recordBinding(item, cell: cell, success: self.postModel(at: item.index) != nil)
    }

  // MARK: 初始化

  /// 外观档订阅句柄（RAII：释放即注销）。
  private var appearanceObservation: TiebaPreferenceObservation?
  /// VoiceOver 开关通知句柄。
  /// deinit（nonisolated）要移除观察者；NSObjectProtocol 不可跨隔离传递。
  private nonisolated(unsafe) var readingObservers: [NSObjectProtocol] = []
  static var needsReadingElements: Bool {
    UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning || UIAccessibility.isSpeakScreenEnabled
  }

  public override init(frame: CGRect) {
    super.init(frame: frame)
    // [Alpha 混合] 扁平档：容器与 collectionView 都铺满不透明系统底，声明不透明
    // 省掉每层 alpha 混合；卡片档保持透明（圆角卡之间的 grouped 页底要透出来）。
    applyFlatSurface()
    clipsToBounds = true

    addSubview(collectionView)
    collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    collectionView.frame = bounds
    collectionView.delegate = self
    collectionView.dataSource = dataSource
    collectionView.prefetchDataSource = self

    // ⚠️ 三个 cell 注册必须在这里就建好，不能等 cellProvider 首次访问 lazy 属性再建：
    // UIKit 会断言"registration 是在 cell provider 里创建的"并抛
    // NSInternalInconsistencyException（真机崩溃原文：Attempted to dequeue a cell
    // using a registration that was created inside … a UICollectionViewDiffableDataSource
    // cell provider）。三条具名访问就是"提前创建"本身——三者泛型不同，别写成数组。
    _ = simpleCellRegistration
    _ = feedCellRegistration
    _ = postCellRegistration

    refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
    refreshControl.tintColor = palette.base.primary
    collectionView.refreshControl = refreshControl

    // 外观档（卡片 ↔ 扁平）切换：整表重配走的是同一批 cell/行实例，行视图的
    // isOpaque / 行底色不会随配置自动回退 —— 由列表容器统一监听一次、重刷自身
    // 与在屏行（避免每行各挂一套样式监听）。
    appearanceObservation = TiebaPreferenceChange.observe(key: TiebaListAppearance.key) { [weak self] in
      self?.refreshVisibleRowsSurface()
    }
    readingObservers = [
      UIAccessibility.voiceOverStatusDidChangeNotification,
      UIAccessibility.switchControlStatusDidChangeNotification,
      UIAccessibility.speakScreenStatusDidChangeNotification
    ].map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshVisibleRowsAccessibilityLayout() }
      }
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  deinit {
    for observer in readingObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    prefetcher.stopPrefetching()
    // P2：延迟预取表随列表一起清掉，不把行下标残留在即将析构的 Set 里。
    deferredPrefetchIndexes.removeAll()
    // 销毁即交还保活位（否则 pin 表会留下永不再显示的页键，等于把 LRU 预算漏掉）。
    nearbyModelTask?.cancel()
    TiebaRowPagePins.shared.unpin(pinnedPage)
    TiebaRowMetrics.shared.setPinnedIdentities([], width: 0, owner: pinOwner)
    TiebaSimpleRowMetrics.shared.setPinnedIdentities([], width: 0, owner: pinOwner)
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    if !tiebaViewIsAlreadyAtFrame(collectionView, bounds) {
      collectionView.frame = bounds
    }
    // 宽度变化 = 行宽变化（高度缓存按宽度键控）：显式让 section provider 按新宽度
    // 重跑（量化口径见 TiebaLayout）。
    if bounds.size != lastLaidOutSize {
      lastLaidOutSize = bounds.size
      // 尺寸变化（旋转/分屏）同样入队：入队本身唤醒主队列，下一轮 runloop 立刻失效，
      // 仍落在显示刷新前的那次 commit——不会把新行宽拖到下一次无关事件。
      // （紧随其后的 reapplyPageIfNeeded → setPage 的强失效与它合并成同一次。）
      geometryInvalidations.invalidate()
      // setPage 早于首次布局时行宽为 0，行数查到 0、快照为空；布局拿到真实宽度
      // 后按新行宽重查一次（否则列表永久空白）。
      reapplyPageIfNeeded()
    }
    // 内容不足一屏时也要触发触底（首帧即 onEndReached 同语义）。
    updateReachEnd()
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()
    // M-B ①：离窗时复位装饰闸门（甩动中被 push 的页面盖住时 delegate 会断流，
    // 不复位会把闸门停在「关」，别的页面刚打开时装饰动画也不播）。
    if !tiebaIsOnScreen {
      interruptEntrance()
      TiebaMotionWiring.resetDecorationGate()
    }
    if tiebaIsOnScreen { hasBeenOnScreen = true }
    updatePrefetcherPause()
    // 挂窗 = 开始显示 → 保活当前页；离窗（被 push 的帖子页盖住、或整页销毁）
    // = 交还给 LRU。返回这一屏时列表不会重推，靠的正是这层保活 + 缺页自愈。
    syncPagePin()
  }

  // 这里原先有两个**假高度**兜底（simple 行 72 / feed 行 160）。它们防的是同一个窗口：
  // 「同一内容在当前宽度下还没测过」（内容键把宽度算进了键，换宽后必然如此）。
  // 现在那个窗口由 frameHeight(at:width:syncRemeasure:) 的**同步补测**（TiebaRowMetrics.ensureFeedRow /
  // TiebaPostRowMetrics.ensureRow）当场关掉——不再需要任何与这一行无关的常量。
  // 残留的"连源都没有"那一帧走 rememberedHeights（这一行自己的上一次真实高度）。
  //
  // [N3] 但同步补测**只对可见窗口做**（syncRemeasureWindow）：换宽度后首个布局趟若为整页
  // 每一行当场跑 TextKit（400 楼 = 主线程数百次 1-5ms 排版），旋转动画与分屏拖动会冻结
  // 数百 ms～秒级，且分屏每个 0.5pt 量化步进都重来一轮。窗口之外的行这一帧顶它们**自己
  // 上一次的真实高度**（rememberedHeights，不是被删掉的常量假高度），随后由宿主页在后台按
  // 新宽度重测重推（TiebaPostListPageController.viewDidLayoutSubviews 的 resized 分支），
  // 或它们滚进可见窗口时当场补测——两条路都会让高度回到权威值。

  /// 每行**上一次真实测量**的高度（只在当前页内有效，换页即清）。
  /// 它与被删掉的假高度的区别：假高度是一个常量（与这一行毫无关系），
  /// 这里是这一行自己刚测出来的数——只在"连源数据都不在了"的那一帧顶一下。
  var rememberedHeights: [Int: CGFloat] = [:]

  /// 可见窗口外多补几行：滚动时下一屏的行常落在窗口外沿，缓冲几行免得"滚一行补测一行"。
  static let syncRemeasureBuffer = 4
}
