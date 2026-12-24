// 系统剪贴板（UIPasteboard.general）——替代旧实现的剪贴板能力。
//
// 全仓调用只有写字符串（复制链接/标题/正文），url / image / html 三种格式零调用。
// 旧实现写入入口写的也是 general.string——换实现不能换剪贴板：写进
// UIPasteboard(name:) 或某个 WKWebView 的选择剪贴板，用户在系统其它 App 里就
// 复制/粘贴不到。
//
// 线程：UIPasteboard 是 UIKit 对象，只在主线程碰，整个类型 @MainActor 隔离。
import UIKit

@MainActor
enum TiebaClipboard {
  static func setString(_ text: String) {
    UIPasteboard.general.string = text
  }

}
