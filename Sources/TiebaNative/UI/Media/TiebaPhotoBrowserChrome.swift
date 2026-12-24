// 从 TiebaPhotoBrowser.swift 拆出（H10 千行文件拆分）：动作控制器 + 页码药丸。
// 纯搬运：整类型逐字搬走。

import JXPhotoBrowser
import Nuke
import UIKit

@MainActor
final class TiebaPhotoBrowserActionController {
  /// 胶囊提示宿主（浏览器 view）。weak：会话释放即失效。
  weak var pillHost: UIView?
  /// Alert/分享面板的宿主 VC（浏览器自身）。
  weak var presenter: UIViewController?

  /// 胶囊视图。**不能在存储属性默认值里直接 TiebaPhotoBrowserPillView()**：
  /// Swift 6.4 对"nonisolated 上下文里的 main actor 隔离默认值"是硬错误
  /// （UIView 子类的 init 是 @MainActor，@preconcurrency 也降不了级，见
  /// TiebaNavBarChrome 184 同源问题）。改为首次访问时在 @MainActor 上惰性创建。
  private var pillStorage: TiebaPhotoBrowserPillView?
  private var pill: TiebaPhotoBrowserPillView {
    if let pillStorage { return pillStorage }
    let created = TiebaPhotoBrowserPillView()
    pillStorage = created
    return created
  }
  private var isSaving = false
  private var isSharing = false
  /// 动作进行中自持：查看器被关闭（会话释放）时保存/分享不半路丢失。
  private var selfRetain: TiebaPhotoBrowserActionController?

  /// 底部胶囊的停靠位：安全区底再上移 `Space.l × 4`（= 96pt）。
  /// 值来自旧底部缩略条时代的实测让位量，用于避开底部页码点（点 + 44pt 触控热区）；
  /// 锚在 `safeAreaLayoutGuide` 后系统已扣掉 home 指示条，这里只留内容让位，
  /// 不再像旧版那样把安全区差值重复叠进常数里。
  private static let pillBottomInset: CGFloat = TiebaDesignSystem.Space.l * 4

  /// 把胶囊挂到宿主 view：底部居中，底边锚**安全区底**再上移 `pillBottomInset`
  /// （旧实现锚在 view 底、再把 96 叠在屏幕底，home 指示条机型上位置错误；
  /// 锚到 safeAreaLayoutGuide 后由系统统一处理底部安全区，无需再算差值）。
  /// 最大宽 min(宿主 82%, 浮动条上限)。
  func attach(to host: UIView) {
    pillHost = host
    pill.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(pill)
    NSLayoutConstraint.activate([
      pill.centerXAnchor.constraint(equalTo: host.centerXAnchor),
      pill.bottomAnchor.constraint(
        equalTo: host.safeAreaLayoutGuide.bottomAnchor,
        constant: -Self.pillBottomInset
      ),
      pill.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, multiplier: 0.82),
      pill.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.floatingMaxWidth),
      pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 112),
    ])
  }

  /// 执行动作（穷举 switch：新增动作必须在这里落地，不再有 default 静默吞掉）。
  /// save-original 用原图档（originUrl），origin 缺失时菜单不展示该项（对齐旧实现 showOriginalBtn）；
  /// view-original 是视图状态（逐页切档），由调用方先行分流，这里只做兜底。
  func perform(action: TiebaPhotoBrowserAction, item: TiebaPhotoItem) {
    switch action {
    case .save:
      save(url: item.url)
    case .saveOriginal:
      save(url: item.originUrl ?? item.url)
    case .share:
      share(item: item)
    case .viewOriginal:
      break
    }
  }

  /// 瞬时失败提示（图片加载失败等）。M-A 起全 App 一句话反馈统一走 TiebaStatusPill
  /// （顶部玻璃胶囊，1.8s 自动收起）；底部 pill 只保留保存/分享的进度与结果态。
  func showTransientFailure(_ text: String) {
    TiebaStatusPill.shared.show(message: text, style: .error)
  }

  // MARK: 保存

  private func save(url: URL) {
    guard !isSaving else { return }
    isSaving = true
    retainWhileBusy()
    pill.show(text: "正在保存…", progress: 0)
    TiebaPhotoBrowserImageLoader.data(
      url,
      progress: { [weak self] fraction in
        self?.pill.update(progress: fraction)
      },
      completion: { [weak self] result in
        guard let self else { return }
        switch result {
        case .success(let data):
          self.writeToPhotoLibrary(data: data) { [weak self] result in
            guard let self else { return }
            self.isSaving = false
            self.releaseWhenIdle()
            switch result {
            case .success:
              // 旧查看器 hapticForScene('action-success') → 场景触觉统一入口
              // （档位/波形吃用户的 hapticsSceneStyles 覆盖，与其它页面同一套语义）。
              TiebaSceneHaptics.fire("action-success")
              // 结果提示统一走全局状态胶囊（底部 pill 只负责保存进度）。
              self.pill.hide()
              TiebaStatusPill.shared.show(message: "保存成功", style: .success)
            case .failure(let error):
              self.pill.hide()
              self.handleSaveFailure(error)
            }
          }
        case .failure(let error):
          self.isSaving = false
          self.releaseWhenIdle()
          self.pill.hide()
          self.handleSaveFailure(error)
        }
      }
    )
  }

  private func handleSaveFailure(_ error: Error) {
    if case TiebaPhotoBrowserError.permissionDenied = error {
      presentAlert(title: "权限不足", message: "请在设置中允许访问相册以保存图片")
      return
    }
    presentAlert(title: "保存失败", message: Self.readableMessage(error) ?? "无法保存图片到相册")
  }

  /// 2026-09-12：写入实现抽到 TiebaPhotoLibrary（上层 saveImageToGallery 退场
  /// 旧相册库后要与查看器共用同一份 addOnly 授权 + 写入语义）；本方法
  /// 只保留"查看器保存"这个调用点，错误契约不变（permissionDenied → "权限不足"，
  /// completion 恒在主线程回调）。
  private func writeToPhotoLibrary(
    data: Data,
    completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void
  ) {
    TiebaPhotoLibrary.save(data: data, completion: completion)
  }

  // MARK: 分享

  private func share(item: TiebaPhotoItem) {
    guard !isSharing else { return }
    isSharing = true
    retainWhileBusy()
    // 旧查看器 hapticForScene('press') → 场景触觉统一入口（与其它页面同一套语义）。
    TiebaSceneHaptics.fire("press")
    pill.show(text: "正在准备分享…", progress: 0)
    TiebaPhotoBrowserImageLoader.data(
      item.url,
      progress: { [weak self] fraction in
        self?.pill.update(progress: fraction)
      },
      completion: { [weak self] result in
        guard let self else { return }
        self.isSharing = false
        self.releaseWhenIdle()
        self.pill.hide()
        switch result {
        case .success(let data):
          self.presentShareSheet(data: data, sourceURL: item.url)
        case .failure(let error):
          self.presentAlert(title: "分享失败", message: Self.readableMessage(error) ?? "图片下载失败，请稍后重试")
        }
      }
    )
  }

  /// @MainActor：TiebaShareSheet 是 MainActor 隔离（present 类操作），调用点
  /// （share 的 completion）本来就是 @MainActor 闭包，这里把隔离显式写进签名。
  @MainActor
  private func presentShareSheet(data: Data, sourceURL: URL) {
    guard let presenter, presenter.view.tiebaIsOnScreen else { return }
    TiebaPhotoLibrary.sweepStaleTemporaryFilesIfNeeded()
    Task { [weak self] in
      do {
        let fileURL = try await Self.writeTemporaryFile(data: data, sourceURL: sourceURL)
        guard let self, let presenter = self.presenter, presenter.view.tiebaIsOnScreen else {
          try? FileManager.default.removeItem(at: fileURL)
          return
        }
        // 呈现收敛到 TiebaShareSheet（与上层门面 sharePresent 同一份实现）：
        // iPad 锚点/completion 时序只有一处，成功与否由返回值判断（不在窗口上=false）。
        let presented = TiebaShareSheet.present(fileURL: fileURL, from: presenter) {
          // 分享结束即清理临时文件（成功/取消/失败都清）。
          try? FileManager.default.removeItem(at: fileURL)
        }
        if !presented {
          try? FileManager.default.removeItem(at: fileURL)
        }
      } catch {
        guard let self else { return }
        self.presentAlert(title: "分享失败", message: Self.readableMessage(error) ?? "无法创建分享文件")
      }
    }
  }

  /// 分享临时文件：文件名按数据魔数定扩展名（GIF 保 .gif，系统按动图分享）。
  /// 写盘放 detached：原图可达数 MB，不能在主线程同步写。
  private nonisolated static func writeTemporaryFile(data: Data, sourceURL: URL) async throws -> URL {
    let ext = fileExtension(for: data, fallbackURL: sourceURL)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("tieba_share_\(UUID().uuidString).\(ext)")
    try await Task.detached(priority: .userInitiated) {
      try data.write(to: url, options: .atomic)
    }.value
    return url
  }

  private nonisolated static func fileExtension(for data: Data, fallbackURL: URL) -> String {
    if data.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" } // "GIF8"
    if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" } // ‰PNG
    if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" } // JPEG SOI
    if data.starts(with: [0x52, 0x49, 0x46, 0x46]) { return "webp" } // RIFF（图床仅 webp）
    let ext = fallbackURL.pathExtension.lowercased()
    return ext.isEmpty ? "jpg" : ext
  }

  // MARK: 提示

  private func presentAlert(title: String, message: String) {
    guard let presenter, presenter.view.tiebaIsOnScreen,
          presenter.presentedViewController == nil else { return }
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    presenter.present(alert, animated: true)
  }

  private static func readableMessage(_ error: Error) -> String? {
    if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
      return localized
    }
    let message = (error as NSError).localizedDescription
    return message.isEmpty ? nil : message
  }

  private func retainWhileBusy() {
    selfRetain = self
  }

  private func releaseWhenIdle() {
    guard !isSaving, !isSharing else { return }
    selfRetain = nil
  }
}

// MARK: - 底部胶囊提示（保存进度/结果；样式对齐旧查看器 styles.savePill）

/// 旧查看器底部"保存成功"药丸：rgba(28,28,30,.88) / 圆角 18 / 白 14pt medium /
/// 阴影 / 2.2s 自动消失。这里加一个 3pt 确定进度条（保存/下载进度），
/// 并进行中文案（"正在保存…"/"正在准备分享…"）；底走系统液态玻璃
/// （部署底线 iOS 26，UIGlassEffect 恒可用，不再有低版本分档）。
