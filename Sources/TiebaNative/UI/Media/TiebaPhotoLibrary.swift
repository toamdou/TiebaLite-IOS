// 相册写入（替旧相册库的保存路径）——查看器保存与上层
// saveImageToGallery 共用的唯一实现。
//
// 为什么抽出来（2026-09-12）：TiebaPhotoBrowserActionController 里已有一份
// 经过验证的 addOnly 授权 + PHAssetCreationRequest 写入（查看器三种保存动作
// 都走它）。上层的 saveImageToGallery 原走旧相册库，旧包
// 退场时必须复用同一份逻辑，否则"同一次保存"会出现两套授权语义/两套错误文案。
//
// 为什么是 addOnly：Info.plist 只声明了 NSPhotoLibraryAddUsageDescription
// （添加级）。申请 full 读取（请求读权限）会因为缺少
// NSPhotoLibraryUsageDescription 被系统直接终止进程——这正是旧头像网格在
// 真机上的崩溃面（见 TiebaPhotoPicker.swift 的迁移说明）。
//
// 原始字节直写：GIF 动画 / JPEG 质量都保持（不重新编码，与查看器保存一致）。
//
// 错误类型复用 TiebaPhotoBrowserError：它已是本仓相册写入错误的既有定义
// （查看器 handleSaveFailure 按 case 弹"权限不足"，上层直接展示中文 errorDescription）。
// 新定义一套等于把同一条错误拆成两种判定。
import Foundation
import Photos
import UIKit

enum TiebaPhotoLibrary {
  /// 写相册。completion 恒在主线程回调（调用方持有 UI 状态：保存胶囊/提示）。
  /// 授权被拒返回 TiebaPhotoBrowserError.permissionDenied（文案为中文权限提示）。
  static func save(
    data: Data,
    completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void
  ) {
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      // limited 在 addOnly 下也算可写（与查看器原判定一致，保持行为不变）。
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async { completion(.failure(TiebaPhotoBrowserError.permissionDenied)) }
        return
      }
      PHPhotoLibrary.shared().performChanges({
        let request = PHAssetCreationRequest.forAsset()
        // 原始字节直写：GIF 动画/JPEG 质量都保持（不重新编码）。
        request.addResource(with: .photo, data: data, options: nil)
      }, completionHandler: { success, error in
        DispatchQueue.main.async {
          if success {
            completion(.success(()))
          } else {
            completion(.failure(error ?? TiebaPhotoBrowserError.saveFailed))
          }
        }
      })
    }
  }

  /// 把本地文件写进系统相册（替旧相册库的 saveToLibraryAsync）。
  /// 读盘放后台线程：图片可达数 MB，文件 IO 不能压在主线程上。
  static func saveFile(uri: String) async throws {
    let url = try TiebaFileSystem.url(from: uri)
    let data: Data
    do {
      data = try await Task.detached(priority: .utility) {
        try Data(contentsOf: url)
      }.value
    } catch {
      // 文件不存在/不可读：对用户而言与"图片数据无效"同义（调用方按
      // "保存失败"分支展示），不把 Cocoa 的英文错误透到 UI。
      throw TiebaPhotoBrowserError.invalidImageData
    }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      save(data: data) { result in
        continuation.resume(with: result)
      }
    }
  }

  // MARK: - 临时媒体文件清扫

  /// 本仓写入 tmp 的临时媒体文件前缀（信息流图片/水印/语音下载/查看器分享）。
  /// 这些都是「当次动作结束即可删」的文件；崩溃/被杀时残留由清扫兜底。
  private static let temporaryFilePrefixes = [
    "feed-image-",
    "watermark-",
    "tieba-audio-",
    "tieba_share_",
  ]
  /// 写入 Caches 的临时头像副本前缀（TiebaPhotoPicker.outputURL，选完后可能停在
  /// 编辑页重试上传，故不随即便删；过期/冷启动时按与 tmp 同一套清扫兜底，避免
  /// 用户照片长期残留在缓存目录）。
  private static let cacheTemporaryFilePrefixes = ["portrait_"]
  private static let sweepOnce = TiebaMutex(false)

  /// 清理 tmp 与缓存目录下过期的临时媒体文件。任意线程可调（纯目录 IO，别放主线程调）。
  /// - Parameters:
  ///   - maxAge: 只删除修改时间早于 `now - maxAge` 秒的文件；默认 1 小时，避免误删
  ///     正在展示的系统分享面板所引用的临时文件。冷启动可传 `0` 清掉上一进程残留。
  ///   - now: 便于测试注入当前时间。
  static func sweepStaleTemporaryFiles(olderThan maxAge: TimeInterval = 3600, now: Date = Date()) {
    let fileManager = FileManager.default
    sweep(
      directory: fileManager.temporaryDirectory,
      prefixes: temporaryFilePrefixes,
      olderThan: maxAge,
      now: now,
      fileManager: fileManager
    )
    sweep(
      directory: TiebaFileSystem.cacheDirectory,
      prefixes: cacheTemporaryFilePrefixes,
      olderThan: maxAge,
      now: now,
      fileManager: fileManager
    )
  }

  private static func sweep(
    directory: URL,
    prefixes: [String],
    olderThan maxAge: TimeInterval,
    now: Date,
    fileManager: FileManager
  ) {
    guard let urls = try? fileManager.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
      options: [.skipsHiddenFiles]
    ) else { return }
    for url in urls {
      let name = url.lastPathComponent
      guard prefixes.contains(where: { name.hasPrefix($0) }) else { continue }
      guard let values = try? url.resourceValues(
        forKeys: [.contentModificationDateKey, .isRegularFileKey]
      ), values.isRegularFile != false,
        let modified = values.contentModificationDate,
        now.timeIntervalSince(modified) >= maxAge
      else { continue }
      try? fileManager.removeItem(at: url)
    }
  }

  /// 本次进程内首次调用时在后台扫一次（不占主线程）。用于保存/分享/下载等入口的
  /// 机会式清理；App 启动链路也可以直接调用 `sweepStaleTemporaryFiles()`。
  static func sweepStaleTemporaryFilesIfNeeded() {
    let shouldSweep = sweepOnce.withLock { done -> Bool in
      guard !done else { return false }
      done = true
      return true
    }
    guard shouldSweep else { return }
    _ = Task.detached(priority: .utility) {
      TiebaPhotoLibrary.sweepStaleTemporaryFiles()
    }
  }
}

// 图片「保存到相册 / 分享」的**唯一入口**（H14：原先定义在 Core/Networking/TiebaFeedAPI.swift，
// 与 UI/Media 的相册写入分居两处，看图器只能另写一套）。现在整条链路 —— 水印 → 相册 / 分享 —— 收在这里，
// 与 TiebaPhotoLibrary 的底层写入、TiebaImageWatermark 的渲染、TiebaShareSheet 的面板同目录。
// 调用方（6 个页面共 12 处）只认 TiebaFeedImageActions，换文件不改任何调用点。
/// 信息流图片的「保存照片 / 分享照片」（旧实现图片长按菜单的水印 + 相册 + 分享）。
@MainActor
enum TiebaFeedImageActions {
  static func save(url: String, forumName: String?, presenter: UIViewController?) {
    Task { @MainActor in
      var tempFile: URL?
      do {
        let prepared = try await prepare(url: url, forumName: forumName)
        let file = prepared.file
        tempFile = file
        try await TiebaPhotoLibrary.saveFile(uri: file.absoluteString)
        if let tempFile { try? FileManager.default.removeItem(at: tempFile) }
        TiebaSceneHaptics.fire("action-success")
        showToast("保存成功", on: presenter)
      } catch {
        if let tempFile { try? FileManager.default.removeItem(at: tempFile) }
        TiebaSceneHaptics.fire("action-fail")
        showAlert(title: "保存失败", message: TiebaErrorCopy.message(for: error), on: presenter)
      }
    }
  }

  static func share(url: String, forumName: String?, presenter: UIViewController?, sourceRect: CGRect) {
    Task { @MainActor in
      var tempFile: URL?
      do {
        let prepared = try await prepare(url: url, forumName: forumName)
        let file = prepared.file
        tempFile = file
        guard let presenter else {
          try? FileManager.default.removeItem(at: file)
          return
        }
        let text = prepared.text
        let presented = TiebaShareSheet.present(
          fileURL: file,
          dialogTitle: text.isEmpty ? "分享图片" : "分享图片 — \(text)",
          from: presenter,
          sourceRect: sourceRect
        ) {
          // 分享面板关闭后清理（成功/取消/失败都会回调）。
          try? FileManager.default.removeItem(at: file)
        }
        if !presented {
          try? FileManager.default.removeItem(at: file)
        }
      } catch {
        if let tempFile { try? FileManager.default.removeItem(at: tempFile) }
        TiebaSceneHaptics.fire("action-fail")
        showAlert(title: "分享失败", message: TiebaErrorCopy.message(for: error), on: presenter)
      }
    }
  }

  /// 源图落到临时文件；有水印偏好时直接用数据入口渲染（只写一次盘，且渲染/写盘都在主线程外）。
  /// 同时返回已解析好的水印文案，分享标题直接复用，避免主线程二次读账号档案。
  private static func prepare(
    url: String,
    forumName: String?
  ) async throws -> (file: URL, text: String) {
    TiebaPhotoLibrary.sweepStaleTemporaryFilesIfNeeded()
    guard let target = URL(string: url) else { throw TiebaPhotoBrowserError.invalidImageData }
    // 走 TiebaPhotoBrowser 暴露的 Nuke 取数入口：Referer 注入 + DataCache 与
    // 查看器同一条管线；不要手写 URLSession（贴吧图床防盗链，且会分裂缓存）。
    let data = try await TiebaPhotoBrowserImageLoader.data(target)
    // 偏好读取 + 账号档案解 JSON 都挪到后台：不占主线程，结果与原路径逐字一致。
    let text = await Task.detached(priority: .utility) {
      TiebaFeedImageActions.watermarkText(forumName: forumName)
    }.value
    let file = try await writePreparedFile(data: data, watermarkText: text)
    return (file, text)
  }

  /// 水印渲染 + 单次临时文件写入统一放 detached：图片数据可达数 MB，不能压在主线程。
  private nonisolated static func writePreparedFile(
    data: Data,
    watermarkText: String
  ) async throws -> URL {
    try await Task.detached(priority: .userInitiated) {
      let payload: Data
      if watermarkText.isEmpty {
        payload = data
      } else {
        payload = try TiebaImageWatermark.applyWatermark(data: data, text: watermarkText)
      }
      let temp = FileManager.default.temporaryDirectory
        .appendingPathComponent("feed-image-\(UUID().uuidString).jpg")
      do {
        try payload.write(to: temp, options: .atomic)
      } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
      }
      return temp
    }.value
  }

  /// 与旧实现 resolveWatermarkText 同判据：username = 当前账号昵称，forum_name = 吧名。
  /// nonisolated：偏好/档案缓存本身线程安全，可在后台任务调用（见 prepare）。
  nonisolated static func watermarkText(forumName: String?) -> String {
    guard TiebaPreferenceSnapshot.bool("imageWatermarkEnabled", default: false) else { return "" }
    switch TiebaPreferenceSnapshot.string("imageWatermark") ?? "none" {
    case "username": return TiebaWatermarkAccountNameCache.accountName()
    case "forum_name": return forumName ?? ""
    default: return ""
    }
  }

  private static func showToast(_ text: String, on presenter: UIViewController?) {
    // 结果提示统一走全局状态胶囊（M-A TiebaStatusPill，顶部玻璃胶囊 1.8s 自动收起）。
    // presenter 只作"页面还在屏上"的判据：不在屏就不弹，避免提示挂在别的页面上。
    guard let presenter, presenter.view.tiebaIsOnScreen else { return }
    TiebaStatusPill.shared.show(message: text, style: .success)
  }

  private static func showAlert(title: String, message: String, on presenter: UIViewController?) {
    guard let presenter, presenter.presentedViewController == nil else { return }
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    presenter.present(alert, animated: true)
  }
}

// MARK: - 水印账号昵称缓存

/// 冷启动档案缓存（AuthSecureStorage 的无凭据缓存，与旧实现同一份 KV）。
/// 解析结果按 KV 原始串缓存：原串不变不重复 `JSONSerialization.jsonObject`，
/// 账号切换/资料更新写新原串即自动失效；文案仍按 name → nameShow 顺序取，与旧一致。
private enum TiebaWatermarkAccountNameCache {
  private struct Entry {
    let raw: String
    let name: String
  }

  private static let cache = TiebaMutex<Entry?>(nil)
  private static let key = "@tiebalite:account_profile_cache_v1"

  static func accountName() -> String {
    guard let raw = TiebaKvStore.shared.get(key: key) else { return "" }
    return cache.withLock { state -> String in
      if let state, state.raw == raw { return state.name }
      guard let data = raw.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else {
        state = Entry(raw: raw, name: "")
        return ""
      }
      let name = object["name"] as? String ?? object["nameShow"] as? String ?? ""
      state = Entry(raw: raw, name: name)
      return name
    }
  }
}
