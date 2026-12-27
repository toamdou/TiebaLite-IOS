// 发现 tab 的「热榜」段（旧实现）：热门话题
// 横向胶囊 + 分类 Tab + 排名帖列表；数据 TiebaFeedAPI.hotThreadList。
import UIKit

final class TiebaHotListViewController: UIViewController, TiebaTabReselectable {
  lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
  let refreshControl = UIRefreshControl()
  let stateView = TiebaStateContentView()
  /// 榜单结构骨架（排名行 + 页头占位），替代通用帖子行骨架；加载态覆盖全屏。
  let skeletonView = TiebaHotSkeletonView()
  /// 供发现页 chrome 收缩的只读滚动位置。
  var chromeScrollOffsetY: CGFloat = 0
  var onChromeScrollChange: ((CGFloat) -> Void)?
  /// 父页顶栏（状态栏 + 标题 + 分段）占掉的高度，由 TiebaExploreViewController 下发。
  var chromeTopInset: CGFloat = 0 {
    didSet {
      guard abs(oldValue - chromeTopInset) > 0.5 else { return }
      applyInsets()
    }
  }
  var needsTopAnchorAfterRefresh = false
  var topAnchorGeneration = 0
  /// Dynamic Type 登记：字号档变化时重测 cell/header 并重载。
  var contentSizeRegistration: UITraitChangeRegistration?
  /// 应用内字号/外观档偏好订阅（设置页改字号后返回/在屏时即时重载热榜）。
  var typographyObservation: TiebaPreferenceObservation?
  var lastTypographyGeneration: UInt64 = 0
  /// 外观档世代：卡片/扁平切换必须换页键重测（卡面圆角/边距不同）。
  var lastAppearanceGeneration: UInt64 = 0
  /// 上次布局宽度：宽度变化时让组合布局按新宽度重算居中列。
  private var lastLayoutWidth: CGFloat = 0
  var lastAppliedInsetsTop: CGFloat = -1
  var lastAppliedInsetsBottom: CGFloat = -1
  var lastAppliedColumnInset: CGFloat = -1

  var topics: [TiebaFeedAPI.Hot.Topic] = []
  var tabs: [TiebaFeedAPI.Hot.Tab] = []
  // 本地屏蔽只移除行，排名在下一次成功刷新时才更新。
  struct RankedThread {
    let rank: Int
    let thread: TiebaFeedAPI.Hot.Thread
    var item: TiebaTypedFeedItem { thread.item }
  }
  var threads: [RankedThread] = []
  var activeTab = "all"
  var isReloading = false
  /// 请求代号：加载中点第二个分类时旧响应必须丢弃（否则列表停在旧 tab）。
  var requestSeq = 0
  /// 热榜请求任务：新 reload/分类切换取消旧任务，避免后台空耗与旧刷新回调。
  var reloadTask: Task<Void, Never>?

  /// 页脚三态（与 KindList 同一口径）：内容全部展示 = .none，刷新失败且旧内容仍在
  /// = .retry；首次加载/空列表由 stateView 接管，页脚整体收起（.hidden）。
  var footerState: TiebaKindFooterState = .none
  /// 落地时所用屏蔽表/过滤偏好指纹：聚焦发现条目被其它页面改动时据此重筛缓存行。
  var lastFilterSignature = ""
  /// 状态/列表切换代际：新切换/直接落位作废旧动画 completion，避免旧回调反向隐藏新内容。
  var stateTransitionGeneration = 0
  /// 切分类时保留真实页头（下划线指示线平滑移动 + 内联 spinner），只在首次加载/重试整页骨架。
  var preserveHeaderOnEmptyLoad = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaExploreSurface.listBackground
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    stateView.onButtonPress = { [weak self] _ in self?.reload() }
    stateView.isHidden = true
    // 加载态走独立榜单骨架（TiebaHotSkeletonView）；状态块不再混用通用行骨架。
    stateView.skeletonVariant = nil
    skeletonView.isHidden = true
    collectionView.backgroundColor = .clear
    collectionView.dataSource = self
    collectionView.delegate = self
    collectionView.alwaysBounceVertical = true
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.decelerationRate = TiebaMotionSpec.Scroll.systemDecelerationRate
    collectionView.register(TiebaHotListCell.self, forCellWithReuseIdentifier: TiebaHotListCell.reuseIdentifier)
    collectionView.register(
      TiebaHotHeaderView.self,
      forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
      withReuseIdentifier: TiebaHotHeaderView.reuseIdentifier
    )
    collectionView.register(
      TiebaHotFooterView.self,
      forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
      withReuseIdentifier: TiebaHotFooterView.reuseIdentifier
    )
    refreshControl.tintColor = TiebaChromeTheme.current.tint
    refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
    collectionView.refreshControl = refreshControl
    for subview in [collectionView, skeletonView, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      collectionView.topAnchor.constraint(equalTo: view.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      skeletonView.topAnchor.constraint(equalTo: view.topAnchor),
      skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaHotListViewController, _: UITraitCollection) in
      controller.contentSizeDidChange()
    }
    lastTypographyGeneration = TiebaTypography.generation
    lastAppearanceGeneration = TiebaListAppearance.generation
    typographyObservation = TiebaPreferenceChange.observe(keys: [
      TiebaTypography.bodySizeKey,
      TiebaTypography.uiSizeKey,
      TiebaTypography.followsBodyKey,
      "hideMedia", "imageLoadType", "imageDarkenWhenNight",
      TiebaListAppearance.key,
    ]) { [weak self] in
      MainActor.assumeIsolated {
        self?.reloadForTypographyChangeIfNeeded()
        self?.refreshVisibleHotRanks()
        self?.collectionView.collectionViewLayout.invalidateLayout()
      }
    }
    showState(.loading)
    reload()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    let width = collectionView.bounds.width
    if abs(width - lastLayoutWidth) > 0.5 {
      lastLayoutWidth = width
      refreshVisibleHotRanks()
      collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  isolated deinit {
    reloadTask?.cancel()
  }
}
