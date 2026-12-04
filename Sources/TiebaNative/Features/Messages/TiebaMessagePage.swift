// 消息根屏（TiebaNotificationsViewController）的分页契约。
//
// F-G：消息中心三段 = 回复我的 / 提到我的 / 收到的赞。前两段是
// TiebaMessageListViewController（页码分页），第三段是 TiebaAgreesViewController
// （get_agrees 游标分页，TiebaMessageExtraAPI）。根屏只依赖本协议，不再把页写死成
// 具体类型，后续再加只读私信页等同样套路。
import UIKit

@MainActor
protocol TiebaMessagePage: UIViewController {
  /// 首次加载 / 段切回前台时补拉。
  func loadIfNeeded()
  /// 段切到前台：陈旧判断 + 页度量被挤出时重推。
  func handleBecameVisible()
  /// 底栏重复点击 / tab 重按：回顶并刷新。
  func refreshFromReselect()
  /// trackedScrollView 解析（根屏把唯一滚动名额交给当前页）。
  func resolvedTrackedScrollView() -> UIScrollView?
  /// 主题切换（跟随系统时实时生效）：页内自绘色需重取重刷。
  func screenThemeDidChange()
}

extension TiebaMessageListViewController: TiebaMessagePage {}
