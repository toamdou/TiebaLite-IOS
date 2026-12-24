import UIKit

// 原生页面登记表（类型化路由 → UIViewController），**唯一**一份路由 → 页面映射，
// 也就是**唯一**的页面构造路径：本地跳转与深链解析出的路由都走这里。
//
// 每个 case 的关联值已是领域值（Int/Bool/String?），这里不再从字符串解参数。
//
// ⚠️ 原生页面一律写成**普通 UIViewController**：标题/栏按钮/状态栏/滚动视图
// 跟踪这些壳能力由 TiebaNavigationShell 提供。

/// 原生页面的**可选**契约：只用来声明「本屏的标题 / 状态栏字色」。
///
/// 为什么不直接用 `navigationItem.title`：压栈的是宿主壳（TiebaRouteHostViewController），
/// UINavigationController 只认它的 navigationItem，子 VC 的会被忽略。所以要靠
/// 这两个属性把意图传上去，由壳落到 navigationItem 上。
/// 不实现本协议也完全合法（那就用路由表里的静态标题 + 全局默认状态栏字色）。
@MainActor
public protocol TiebaNativeScreen: UIViewController {
  /// 本屏标题。nil = 用路由表里的标题。
  var screenTitle: String? { get }
  /// 本屏是否要系统大标题（根栈已统一打开 navigationBar.prefersLargeTitles）。
  /// 只有 tab 根屏（关注 / 动态 / 消息 / 我的）声明 true：一进屏展开大标题、
  /// 上滑收成小标题；压栈子页保持默认 false，走系统小标题 + 返回箭头。
  var screenPrefersLargeTitle: Bool { get }
  /// nil = 跟随导航壳的全局默认（TiebaNavigator.defaultStatusBarStyle）。
  var preferredScreenStatusBarStyle: UIStatusBarStyle? { get }
  /// 本屏自绘的右侧栏按钮（nil = 无）。宿主落到自己的 navigationItem 上；
  /// 内容随数据变化时页面自己再调 host.syncNativeScreenChrome() 刷新。
  var screenRightBarItems: [UIBarButtonItem]? { get }
  /// 本屏自绘的左侧栏按钮（nil = 保留系统的返回箭头）。
  var screenLeftBarItems: [UIBarButtonItem]? { get }
  /// 本屏声明的导航栏居中 titleView（原生分段等）。nil = 不设。
  /// 与 left/right items 同理：子 VC 的 navigationItem 会被忽略，必须由宿主落地。
  var screenTitleView: UIView? { get }
  /// 本屏的原生搜索控制器（落到宿主的 navigationItem.searchController）。nil = 无。
  /// 控制器由页面自己持有（导航栏会跟着 item 复用它，页面别每次现造新的）。
  var screenSearchController: UISearchController? { get }
  /// 原生搜索栏是否随滚动收起。默认 true（系统默认）；搜索页这类「搜索栏就是本屏主体」
  /// 的页面声明 false，避免一进来就被卷走。
  var screenHidesSearchBarWhenScrolling: Bool { get }
  /// 本屏是否要求系统导航栏整条隐藏（自绘顶栏的根屏：动态页的悬浮分段胶囊）。
  /// 默认 false —— 原生栏可见、标题/搜索/右侧按钮走系统；声明 true 的屏由导航代理
  /// 在 willShow/didShow 时按屏隐藏（返回上一屏时自动还原）。
  var screenPrefersNavigationBarHidden: Bool { get }
  /// 应用主题变化（含**跟随系统**时的实时切换，见 TiebaAppBootstrap.observeTraitChanges）。
  /// 导航壳会对在场的每个宿主（含其子 VC 树）回调一次；需要重着色自绘内容的屏在这里
  /// 重取主题重刷（一般就是调自己的 applyPalette）。
  func screenThemeDidChange()
  /// 双击顶栏 / 状态栏回顶时由页面自定义归位（如 JXPaging 需要同时重置主表与当前子列表）。
  /// 返回 true 表示已处理；默认 false 由导航壳回退到主滚动视图。
  @discardableResult
  func screenScrollToTop(animated: Bool) -> Bool
  /// 页面自定义交给系统跟踪的主滚动视图（如 JXPaging 选择当前子列表以支持底栏收纳/边缘效果）。
  /// nil 表示由壳按视图树自动挑选。
  func screenPrimaryScrollView() -> UIScrollView?
}

public extension TiebaNativeScreen {
  var screenTitle: String? { nil }
  var screenPrefersLargeTitle: Bool { false }
  var preferredScreenStatusBarStyle: UIStatusBarStyle? { nil }
  var screenRightBarItems: [UIBarButtonItem]? { nil }
  var screenLeftBarItems: [UIBarButtonItem]? { nil }
  var screenTitleView: UIView? { nil }
  var screenSearchController: UISearchController? { nil }
  var screenHidesSearchBarWhenScrolling: Bool { true }
  var screenPrefersNavigationBarHidden: Bool { false }
  func screenThemeDidChange() {}
  func screenScrollToTop(animated: Bool) -> Bool { false }
  func screenPrimaryScrollView() -> UIScrollView? { nil }
}

/// 类型化路由 → 原生页面。路由表（TiebaRoute.name）里登记过的每一条都在这里落地，
/// 返回非可选：**没有**「路由名对不上就换别的页面」的兜底分支。
///
/// @MainActor：VC 构造必须在主线程；调用点在 TiebaNavigator.makeHost 的
/// MainActor.assumeIsolated 块内（导航壳的全部入口本来就在主线程，见其注释）。
@MainActor
public enum TiebaNativeRouteTable {
  public static func make(_ route: TiebaRoute) -> UIViewController {
    switch route {
    // 找不到页面：纯静态屏，无共享状态、无网络、不渲染参数。
    case .notFound:
      return TiebaNotFoundViewController()
    // 关于：表单 + 原生更新检查 + 结果弹窗
    //（页面局部状态，不读共享状态；仅从原生 KV 现读 lightTheme/darkTheme）。
    case .settingsAbout:
      return TiebaAboutViewController()
    // 内置浏览器：工具栏 + WKWebView；url/title
    // 是类型化参数（原生直接解析）。
    case .webview(let url, let title):
      return TiebaWebViewController(url: url, title: title)
    // 吧页：frsPage proto + 关注/签到，滚动头 =
    // 吧名片/分段/排序/分类行。
    case .forum(let name, let forumId):
      return TiebaForumViewController(name: name, forumId: forumId)
    // 吧三页：数据走 TiebaForumAPI。
    case .forumDetail(let name, let forumId):
      return TiebaForumDetailViewController(name: name, forumId: forumId)
    case .forumRules(let name, let forumId):
      return TiebaForumRulesViewController(name: name, forumId: forumId)
    case .forumBawu(let name, let forumId):
      return TiebaBawuTeamViewController(name: name, forumId: forumId)
    // 吧成员：proto 会员信息 + web 兜底/排行。
    case .forumMembers(let name, let forumId):
      return TiebaForumMembersViewController(name: name, forumId: forumId)
    // 帖子详情：pbPage 数据 + post 行列表（主贴卡 +
    // 回复工具栏 = 第 0 行）；浮动胶囊/更多 sheet/跳页/点赞收藏删除全原生。
    case .thread(let id, let postId, let seeLz, let fromFavorites):
      return TiebaThreadViewController(
        threadId: id, postId: postId, seeLz: seeLz, fromFavorites: fromFavorites
      )
    // 楼中楼：pbFloor 数据 + post 行列表
    //（父楼 = 第 0 行）；点赞/删除/查看器/分页全在原生。
    case .subposts(let threadId, let postId, let forumId, let floor, let threadAuthorId, let forumName, let threadTitle):
      return TiebaSubpostsViewController(
        threadId: threadId,
        postId: postId,
        forumId: forumId,
        floor: floor,
        threadAuthorId: threadAuthorId,
        forumName: forumName,
        threadTitle: threadTitle
      )
    // 帖子「更多」sheet：行来自路由参数；
    // 动作经 TiebaThreadMoreSignal 交给帖子页（见该文件）。
    case .threadMore(let id, let canDelete, let seeLz, let sort):
      return TiebaThreadMoreViewController(
        threadId: id, canDelete: canDelete, seeLz: seeLz, sort: sort
      )
    // 登录：通行证 WKWebView + Cookie 提取 + 原生会话激活。
    case .login:
      return TiebaLoginViewController()
    // 账号管理：账号列表/切换/移除 + 退出登录。
    case .account:
      return TiebaAccountViewController()
    // 编辑资料：头像上传 + 昵称/性别/简介。
    case .editProfile:
      return TiebaEditProfileViewController()
    // 屏蔽设置：本地屏蔽项读写原生 KV。
    case .blockSettings:
      return TiebaBlockSettingsViewController()
    // 设置群：
    // 分组列表 = TiebaFormListView，偏好读写全原生（TiebaPreferences）。
    case .settings:
      return TiebaSettingsViewController()
    case .settingsTheme:
      return TiebaThemeSettingsViewController()
    case .settingsHabit:
      return TiebaHabitSettingsViewController()
    case .settingsHaptics:
      return TiebaHapticsSettingsViewController()
    case .settingsImage:
      return TiebaImageSettingsViewController()
    case .settingsOKSign:
      return TiebaOKSignViewController()
    case .settingsMore:
      return TiebaMoreSettingsViewController()
    // 话题详情：feed 行 + 滚动页头，数据走 TiebaTopicAPI。
    case .topic(let id, let name):
      return TiebaTopicViewController(topicId: id, name: name)
    // 关注 tab 根屏：顶栏 + 最近访问 + 关注吧列表。
    case .index:
      return TiebaHomeViewController()
    // 消息 tab 根屏：三段消息列表 + 未读计数。
    // 深链的 initialTab 不入构造：由导航壳转交已常驻的根屏（receiveInitialTab）。
    case .notifications:
      return TiebaNotificationsViewController()
    // 我的 tab 根屏：用户卡片 + 设置表单。
    case .profile:
      return TiebaMyViewController()
    // 发现 tab 根屏：分段 + 推荐/关注/热榜三段。
    case .explore:
      return TiebaExploreViewController()
    // 搜索：系统搜索栏 + 贴吧人三桶 + 历史。
    case .search(let keyword):
      return TiebaSearchViewController(initialKeyword: keyword)
    // 吧内搜索：排序/筛选 + 吧维度历史。
    case .forumSearch(let name, let forumId):
      return TiebaForumSearchViewController(name: name, forumId: forumId)
    // 用户主页：资料卡滚动头 + 贴子/回复/关注的吧
    // 三段 + 粉丝关注 sheet。
    case .user(let uid, let tab):
      return TiebaUserProfileViewController(uid: uid, tab: tab ?? "")
    // 浏览记录：visit_history 表 + 日期分组信息流卡片。
    case .history(let tab):
      return TiebaHistoryViewController(tab: tab ?? "")
    // 我的收藏：store_list + 本地图片快照 + 取消收藏。
    case .threadstore:
      return TiebaThreadStoreViewController()
    }
  }
}
