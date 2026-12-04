// 系统剪贴板（UIPasteboard.general）——替代旧实现的剪贴板能力。
//
// 为什么只做"字符串"三件事：全仓调用只有写字符串（复制链接/标题）与读字符串
// 两类，url / image / html 三种格式零调用。旧实现 iOS 侧的读取入口
// 读的也是 general.string、写入入口写的也是 general.string——换实现不能换
// 剪贴板：写进 UIPasteboard(name:) 或某个
// WKWebView 的选择剪贴板，用户在系统其它 App 里就复制/粘贴不到。
//
// iOS 16+ 的粘贴提示（2026-09-12 核对）：programmatic 读 general.string 会弹
// 系统"允许粘贴"提示，旧实现同样弹——旧实现没有 detectPatterns 预检，
// 也没有 UIPasteControl 之类的抑制手段，本文件不引入任何抑制。
// 系统限制下"剪贴板为空"与"用户拒绝粘贴"都只能看到 nil，旧实现同样返回空串，
// 这里保持同一语义——不编造第二个错误通道。
//
// 线程：UIPasteboard 是 UIKit 对象，只在主线程碰。同步接口可能跑在调用线程
//（DispatchQueue.main.sync 在"主线程等调用方"时会死锁，见 navGoBack 注释），
// 所以整个类型 @MainActor 隔离、原生入口一律 async（与 TiebaCookieStore 同款）。
import UniformTypeIdentifiers
import UIKit

@MainActor
enum TiebaClipboard {
  static func setString(_ text: String) {
    UIPasteboard.general.string = text
  }

}
