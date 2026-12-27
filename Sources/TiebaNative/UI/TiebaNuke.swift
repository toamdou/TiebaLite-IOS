// TiebaLite — Nuke 共享图片管线（TiebaNuke）
//
// 全 App 唯一一条图片缓存/请求管线（2026-09-13 完成收敛，原 TiebaImageIO 已删除）。
// 实际消费方：TiebaPhotoBrowser（大图查看器，GIF 不套处理器保多帧）、
// TiebaFeedRowView / TiebaHotListViewController / TiebaPhotoPreviewViewController、
// TiebaPostRowView（帖子与表情）及全部列表头像、TiebaNavigator 栏内头像、
// TiebaListView 预取器（makePrefetcher）、设置页（setCacheLimits / clearCaches）。
// 禁止再建第二条管线（缓存/请求合并都会分裂，见 performance-guide "Selecting a System"）。
//
// 目标版本：Nuke 14.0.2（本文件按 Nuke 14 的公开 API 编写）。
// 版本事实（2026-12 实测，勿凭记忆改）：
//   - Nuke 12/13/14 都没有发布到 CocoaPods：trunk 最新只到 10.7.1
//     （`pod spec cat Nuke` → 10.7.1；CDN all_pods_versions_3_d_e.txt 同）。
//     12.x 起官方只提供 SwiftPM 与 GitHub Release 的 xcframework 附件。
//     本仓走 Vendor/Nuke 源码 vendor + 本地 podspec（14.0.2，CocoaPods 路径已退役，实际用 Bazel）。
//   - Nuke 14 要求 Xcode 27+ / Swift 6.4 / iOS 16+。
//   - 管线代理协议是嵌套的 `ImagePipeline.Delegate`；`willLoadData(for:urlRequest:pipeline:)`
//     （async，默认实现原样返回）与 `dataLoader(for:pipeline:)` 保留，本文件仍用自定义
//     URLSession 配置做 Referer 注入（URLSession 级 httpAdditionalHeaders 一次写入最省事）。
//   - Nuke 14 移除了 `ImageTask.Event.started`（改走独立代理方法 `imageTaskDidStart`）、
//     Combine 支持、`ImageRequest` 初始化器的 userInfo 形参，并把错误枚举改为
//     @nonexhaustive（switch 需补 @unknown default）。本文件已按 14 的代理签名迁移。
//   - Nuke 14 默认处理器会清掉 `ImageContainer.data`/`.animation`；本文件用
//     TiebaMetadataPreservingProcessor 恢复原始字节/type，保留 GIF 嗅探与宿主播放链路。
//     新默认 `isAnimatedImageParsingEnabled` / `isUsingPrepareForDisplay` 均显式关闭，
//     保持 Nuke 13 时代的解析与 8-bit 输出口径。
//   - 视图级加载（UIImageView 的取消/清图/过渡/复用）**不在本文件**：用
//     NukeExtensions 的 loadImage(with:options:into:…) / cancelRequest(for:)（14 中仍保留，
//     为 soft-deprecated；NukeExtensions 依赖 NukeUI），见 TiebaFeedRowView /
//     TiebaSimpleRows / TiebaHotListViewController 等消费方。
//
// 防盗链：贴吧图床要求 Referer: https://tieba.baidu.com/
//   - 所有图片请求都经本管线注入；不要再手写 URLSession 取图（丢 Referer
//     且会分裂缓存）。
//   - 图片请求不设 User-Agent（TiebaNativeClient 的 `tieba/12.41.7.1`
//     只用于 API 请求）；需要再加头时用 TiebaNukePipelineDelegate(additionalHeaders:)。
//
// 缓存上限：磁盘 400MB（偏好 cacheMaxSizeMb）、内存按磁盘推出（见
// memoryLimitBytes(forDiskBytes:)，磁盘/4 夹 32–96MB）。启动与设置页滑块都经
// setCacheLimits(diskBytes:memoryBytes:) 重设，两处共用同一份公式。
// 磁盘上限对应偏好 cacheMaxSizeMb（默认 400），清缓存必须同时清
// DataCache 与内存 ImageCache（只删目录清不到已解码位图）。
//
// ATS：Nuke 默认 DataLoader 走 URLSession，受 ATS 约束，http:// 图片经
// secureURL(_:) 升级为 https（与旧实现同一策略）。

import Foundation
import ImageIO
import Nuke
import NukeExtensions
import UIKit
#if DEBUG
import os
private let tiebaNukePerfLog = Logger(subsystem: "com.tiebalite.app", category: "image-prefetch")
#endif

// MARK: - 防盗链数据加载器（Referer 注入）

/// Nuke 14 的图片请求拦截点：`ImagePipeline.Delegate.dataLoader(for:pipeline:)`。
///
/// 委托本身不持有可变状态：DataLoader 是 `@unchecked Sendable`（Nuke 内部
/// 已做线程安全），headers 在初始化时一次性写进 URLSessionConfiguration，
/// 因此这里可以安全地 `@unchecked Sendable`（与 TiebaBackgroundSync.swift:12
/// 的既有约定一致；本类无需 NSLock）。
///
/// - note: `ImagePipeline.Delegate` 要求 `AnyObject & Sendable`，
///   并带一组协议扩展默认实现（含 `willLoadData`）；本类覆写 dataLoader / willLoadData /
///   imageTaskDidStart / imageTask。
///
/// [接线 2026-10-05] 原为 `@unchecked Sendable`（人工断言，绕过编译器检查）。现在改成编译器校验的
/// `Sendable`：本类唯一的存储属性是 Nuke 的 `DataLoader`，而 `DataLoader` 自身已经是
/// `@unchecked Sendable`（Vendor/Nuke/Sources/Nuke/Loading/DataLoader.swift:8，Nuke 内部已线程安全），
/// 所以「final 类 + 全部存储属性 Sendable + 无可变状态」三条静态检查全过 —— 不再需要人工断言。
public final class TiebaNukePipelineDelegate: ImagePipeline.Delegate, Sendable {
  /// 注入 Referer 等头的加载器（同一实例服务所有请求）。
  public let dataLoader: DataLoader

  public init(dataLoader: DataLoader) {
    self.dataLoader = dataLoader
    TiebaNuke.installLifecycleObservers()
  }

  /// 便捷构造：默认 Referer + 可选附加头（如需要 User-Agent 时）。
  public convenience init(additionalHeaders: [String: String] = [:]) {
    self.init(dataLoader: TiebaNuke.makeHeaderInjectingDataLoader(additionalHeaders: additionalHeaders))
  }

  // MARK: ImagePipelineDelegate

  public func dataLoader(for request: ImageRequest, pipeline: ImagePipeline) -> any DataLoading {
    BudgetedImageLoader(loader: dataLoader, prefetch: request.priority <= .low)
  }

  /// 只改 URLRequest 的调度元数据，不改 ImageRequest/imageID/processors：
  /// Nuke 的缓存键仍由展示侧同一 request 生成，预取与展示键保持逐字节一致。
  @ImagePipelineActor
  public func willLoadData(
    for request: ImageRequest,
    urlRequest: URLRequest,
    pipeline: ImagePipeline
  ) async throws -> URLRequest {
    var urlRequest = urlRequest
    let network = TiebaNetworkMonitor.shared.snapshot()
    let constrained = network.isExpensive || network.isConstrained || !network.isConnected
    // Nuke 默认 URLRequest.timeoutInterval 是 60s；以前 `> 0 ? 原值 : fallback` 让
    // fallback 永远不生效，弱网/离线要挂满 60s。这里按优先级显式封顶：
    // 预取 15s，查看器/高优 30s，普通展示 20s（昂贵/受限/离线放宽到 30s）。
    let cap: TimeInterval
    if request.priority <= .low {
      cap = 15
    } else if request.priority >= .high {
      cap = 30
    } else {
      cap = constrained ? 30 : 20
    }
    let rawTimeout = urlRequest.timeoutInterval
    let baseTimeout = rawTimeout > 0 ? min(rawTimeout, cap) : cap
    let adjusted = TiebaNetworkMonitor.shared.adjustedTimeout(
      base: baseTimeout,
      maximum: cap
    )
    urlRequest.timeoutInterval = max(1, min(adjusted, cap))
    // 预取/低优任务在受限、昂贵或离线网络下直接失败，别让系统排队挂着浪费资源。
    // allowsPrefetchNetworkWork(for:) 对显式标记的查看器预取放行昂贵链路（±1 已由
    // 调用方限流）；其它预取仍默认拒绝蜂窝/热点。
    if request.priority <= .low, !TiebaNuke.allowsPrefetchNetworkWork(for: request) {
      throw URLError(.dataNotAllowed)
    }
    switch request.priority {
    case .veryHigh, .high, .normal:
      urlRequest.networkServiceType = .responsiveData
    case .low:
      urlRequest.networkServiceType = .default
    case .veryLow:
      urlRequest.networkServiceType = .background
    }
    return urlRequest
  }

  /// 列表缩略图不做渐进解码；只有查看器大图请求（userInfo 带标记）才允许
  /// 渐进预览，避免滚动期每张缩略图都跑增量解码。
  public func previewPolicy(
    for context: ImageDecodingContext,
    pipeline: ImagePipeline
  ) -> ImagePipeline.PreviewPolicy {
    guard TiebaNuke.isProgressiveRequest(context.request) else { return .disabled }
    return ImagePipeline.PreviewPolicy.default(for: context.data)
  }

  /// 非渐进请求在下载中途不创建解码器（少一次增量解码尝试与 decoder 对象分配）。
  public func imageDecoder(
    for context: ImageDecodingContext,
    pipeline: ImagePipeline
  ) -> (any ImageDecoding)? {
    if !context.isCompleted, !TiebaNuke.isProgressiveRequest(context.request) {
      return nil
    }
    if context.isCompleted, context.request.thumbnail != nil,
       context.request.userInfo[TiebaNuke.listThumbnailKey] as? Bool == true {
      return TiebaListDecoder(context: context)
    }
    return pipeline.configuration.makeImageDecoder(context)
  }

  /// Nuke 14 把任务启动拆成独立的 `imageTaskDidStart`（`ImageTask.Event.started` 已移除）。
  /// 可见展示请求开始/预取请求开始时都要取消同键旧退避重试；重试自己发出的请求跳过。
  @ImagePipelineActor
  public func imageTaskDidStart(_ task: ImageTask, pipeline: ImagePipeline) {
    let key = pipeline.cache.makeDataCacheKey(for: task.request)
    let isRetryRequest = Self.isPrefetchRetryRequest(task.request)
    if task.request.priority > .low {
      // 可见展示请求开始会取代同键的预取退避重试。
      Self.cancelPendingPrefetchRetry(for: key)
      Self.clearPrefetchRetryState(for: key)
      return
    }
    // 重试自己发出的请求不能取消自己（否则一启动就被取消）。
    if !isRetryRequest {
      Self.cancelPendingPrefetchRetry(for: key)
    }
  }

  /// 预取失败退避只作用于 low/veryLow 任务；展示侧 normal 以上的失败不在这里
  /// 重试，避免与页面自己的错误态/重试按钮重复请求。键取自 Nuke 的 data cache
  /// key（URL + 处理器），不覆盖 cacheKey，也不会改变处理器参数。
  @ImagePipelineActor
  public func imageTask(
    _ task: ImageTask,
    didReceiveEvent event: ImageTask.Event,
    pipeline: ImagePipeline
  ) {
    let key = pipeline.cache.makeDataCacheKey(for: task.request)
    let isRetryRequest = Self.isPrefetchRetryRequest(task.request)
    if task.request.priority > .low {
      // 可见展示请求成功会取代同键的预取退避重试。
      switch event {
      case .finished(.success):
        Self.cancelPendingPrefetchRetry(for: key)
        Self.clearPrefetchRetryState(for: key)
      default:
        break
      }
      return
    }
    switch event {
    case .finished(.success):
      if !isRetryRequest {
        Self.cancelPendingPrefetchRetry(for: key)
      }
      Self.clearPrefetchRetryState(for: key)
    case .finished(.failure(let error)):
      if case .cancelled = error {
        Self.clearPrefetchRetryState(for: key)
        return
      }
      // 受限/昂贵/离线/后台时不退避重试；预取不值得在弱网下反复打点。
      guard TiebaNuke.allowsOpportunisticNetworkWork else {
        Self.clearPrefetchRetryState(for: key)
        return
      }
      guard let delay = Self.nextPrefetchRetryDelay(for: key) else { return }
      let request = task.request
      let pipeline = pipeline
      let token = Self.nextPrefetchRetryToken()
#if DEBUG
      tiebaNukePerfLog.debug(
        "prefetch retry scheduled path=\(request.url?.path ?? "", privacy: .public)"
      )
#endif
      let retryTask = Task.detached(priority: .utility) {
        defer { Self.removePendingPrefetchRetry(for: key, token: token) }
        let nanos = UInt64(max(delay, 0.05) * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanos)
        guard !Task.isCancelled else { return }
        guard TiebaNuke.allowsOpportunisticNetworkWork else {
          Self.clearPrefetchRetryState(for: key)
          return
        }
        let retry = pipeline.imageTask(with: Self.markedRetryRequest(request))
        _ = try? await retry.response
      }
      Self.storePendingPrefetchRetry(retryTask, for: key, token: token)
    default:
      break
    }
  }

  private struct PrefetchRetryState {
    var attempts: Int
    var nextAttemptAt: TimeInterval
  }

  /// 重试请求的 userInfo 标记：让 delegate 能识别「这是退避重试自己发出的请求」，
  /// 不把它当成新的预取/展示请求而取消自己。userInfo 不参与任何缓存/任务键。
  private static let prefetchRetryKey = ImageRequest.UserInfoKey("com.tiebalite.prefetch-retry")

  private static func isPrefetchRetryRequest(_ request: ImageRequest) -> Bool {
    (request.userInfo[prefetchRetryKey] as? Bool) == true
  }

  private static func markedRetryRequest(_ request: ImageRequest) -> ImageRequest {
    var copy = request
    var info = request.userInfo
    info[prefetchRetryKey] = true
    copy.userInfo = info
    return copy
  }

  private struct PendingPrefetchRetry: Sendable {
    let token: UInt64
    let task: Task<Void, Never>
  }

  private static let prefetchRetryStates = TiebaMutex<[String: PrefetchRetryState]>([:])
  private static let pendingPrefetchRetries = TiebaMutex<[String: PendingPrefetchRetry]>([:])
  private static let prefetchRetryToken = TiebaMutex<UInt64>(0)
  private static let prefetchRetryDelays: [TimeInterval] = [0.75, 2.0, 4.0]

  private static func nextPrefetchRetryToken() -> UInt64 {
    prefetchRetryToken.withLock { token in
      token &+= 1
      return token
    }
  }

  private static func storePendingPrefetchRetry(
    _ task: Task<Void, Never>,
    for key: String,
    token: UInt64
  ) {
    let previous = pendingPrefetchRetries.withLock { pending -> Task<Void, Never>? in
      let old = pending[key]?.task
      pending[key] = PendingPrefetchRetry(token: token, task: task)
      return old
    }
    previous?.cancel()
  }

  private static func removePendingPrefetchRetry(for key: String, token: UInt64) {
    pendingPrefetchRetries.withLock { pending in
      if pending[key]?.token == token {
        pending.removeValue(forKey: key)
      }
    }
  }

  private static func cancelPendingPrefetchRetry(for key: String) {
    let task = pendingPrefetchRetries.withLock { pending in
      pending.removeValue(forKey: key)?.task
    }
    task?.cancel()
  }

  static func cancelAllPrefetchRetries() {
    let tasks = pendingPrefetchRetries.withLock { pending -> [Task<Void, Never>] in
      let tasks = pending.values.map(\.task)
      pending.removeAll(keepingCapacity: false)
      return tasks
    }
    for task in tasks { task.cancel() }
    prefetchRetryStates.withLock { $0.removeAll(keepingCapacity: false) }
  }

  private static func nextPrefetchRetryDelay(for key: String) -> TimeInterval? {
    let now = Date().timeIntervalSince1970
    return prefetchRetryStates.withLock { states in
      // 失败键常驻会随滚动无限增长；超过上限的旧条目整表丢弃，退避本身不是
      // 正确性状态，丢掉最多让某张图重新从第一档退避开始。
      if states.count > 256 {
        states.removeAll(keepingCapacity: true)
      }
      guard let state = states[key] else {
        let delay = prefetchRetryDelays[0] + Double.random(in: 0...0.25)
        states[key] = PrefetchRetryState(attempts: 1, nextAttemptAt: now + delay)
        return delay
      }
      guard now + 0.05 >= state.nextAttemptAt else { return nil }
      let nextAttempt = state.attempts + 1
      guard nextAttempt <= prefetchRetryDelays.count else {
        states.removeValue(forKey: key)
        return nil
      }
      let delay = prefetchRetryDelays[nextAttempt - 1] + Double.random(in: 0...0.25)
      states[key] = PrefetchRetryState(attempts: nextAttempt, nextAttemptAt: now + delay)
      return delay
    }
  }

  private static func clearPrefetchRetryState(for key: String) {
    prefetchRetryStates.withLock { states in
      _ = states.removeValue(forKey: key)
    }
  }
}

// MARK: - 列表显示档处理器（保留完整构图）

/// 列表显示档：**保留完整构图**的短边下采样（aspectFill 缩放、不裁切）。
///
/// 背景（2026-12-03 用户报"点开图片先放大被裁切的缩略图，完整图到了四周突然
/// 多出来"）：`ImageProcessors.Resize(crop: true)` 的产物是"视图框形状"的位图
/// （横图上下/左右被物理裁掉）。作为列表显示没问题，但同一张位图还会被查看器
/// 转场当成首帧（`TiebaPhotoBrowserSession.installSourceThumbnail`）：缩放动画的
/// 终点按图片真实比例落位，起手却是裁切比例 → 完整图到达时几何和内容一起跳。
///
/// 改法：按**短边**下采样、保留整张图（aspectFill + crop:false），列表视图仍是
/// `.scaleAspectFill`，视觉与原先逐像素一致，但位图里带着完整构图，转场可复用。
///
/// 极端长图兜底：原始宽高比 > 3（横）或 < 1/3（竖）时，完整构图位图的像素量会
/// 成倍于视图框（1:4 竖图 = 4×），列表滚动时解码/纹理上传被成倍放大，这类图退回
/// `crop: true`。转场侧一旦发现源位图比例与条目真实宽高不符，会另取完整构图缩略图
/// （见 `TiebaPhotoBrowserSession.installSourceThumbnail`），不会拿裁切位图当 zoom 图。
/// Nuke 14 的默认 `process(_:context:)` 会把 `ImageContainer.data` / `.animation`
/// 清掉（处理后的位图不再描述原始动画）。本仓的 GIF 识别与宿主播放器（TiebaGIFPlayer）
/// 依赖原始字节留在 `container.data`（Nuke 13 默认桥会保留）；这里包一层并恢复
/// 元数据，保持行为不变，同时缓存键仍用内层处理器的 identifier（不制造新键）。
struct TiebaMetadataPreservingProcessor: ImageProcessing {
  let base: any ImageProcessing

  var identifier: String { base.identifier }
  var hashableIdentifier: AnyHashable { base.hashableIdentifier }

  func process(_ image: PlatformImage) -> PlatformImage? {
    base.process(image)
  }

  func process(_ container: ImageContainer, context: ImageProcessingContext) throws -> ImageContainer {
    let output = try base.process(container, context: context)
    guard container.data != nil || container.animation != nil else { return output }
    var result = output
    result.data = container.data
    result.animation = container.animation
    result.type = container.type
    return result
  }
}

struct TiebaAspectPreservingDisplayResize: ImageProcessing {
  /// 保留完整构图的宽高比上界：超出（> N 或 < 1/N）视为极端长图，退回裁切。
  static let maximumAspectRatio: CGFloat = 3

  private let pixelSize: CGSize
  private let fullComposition: ImageProcessors.Resize
  private let cropped: ImageProcessors.Resize

  init(pixelSize: CGSize) {
    let size = CGSize(
      width: max(pixelSize.width.rounded(), 1),
      height: max(pixelSize.height.rounded(), 1)
    )
    self.pixelSize = size
    // 必须允许放大：位图按短边=视图框短边落位，小图由视图放大（与原 crop 口径一致）。
    fullComposition = ImageProcessors.Resize(
      size: size,
      unit: .pixels,
      contentMode: .aspectFill,
      crop: false,
      upscale: true
    )
    cropped = ImageProcessors.Resize(
      size: size,
      unit: .pixels,
      contentMode: .aspectFill,
      crop: true,
      upscale: true
    )
  }

  /// 解码后的图（`UIImage.size` 在 Nuke 解码产物里 = 像素尺寸，scale 恒 1）比例
  /// 是否极端。取不到尺寸时按"正常"处理（保留完整构图，宁可多占内存不裁构图）。
  func isExtremeAspectRatio(_ size: CGSize) -> Bool {
    guard size.width > 0, size.height > 0 else { return false }
    let ratio = size.width / size.height
    return ratio > Self.maximumAspectRatio || ratio < 1 / Self.maximumAspectRatio
  }

  func process(_ image: PlatformImage) -> PlatformImage? {
    isExtremeAspectRatio(image.size)
      ? cropped.process(image)
      : fullComposition.process(image)
  }

  /// 缓存键：绑定像素尺寸 + 阈值版本。两个分支共用同一个键是安全的——同一张图
  /// 在同一组参数下走哪条分支由图片自身比例唯一决定；阈值变了改版本号即可
  /// （内存缓存随进程重启清空，DataCache 只存原始字节，不会留下旧产物）。
  var identifier: String {
    "com.tiebalite.display.aspect-preserving.w\(Int(pixelSize.width))h\(Int(pixelSize.height)).ratio\(Int(Self.maximumAspectRatio))"
  }
}

// 在解码队列确认实际格式。CDN 的扩展名和响应头都不能保证是静态图。
private struct TiebaListDecoder: ImageDecoding {
  let context: ImageDecodingContext

  func decode(_ data: Data) throws -> ImageContainer {
    if let source = CGImageSourceCreateWithData(data as CFData, nil),
       let type = CGImageSourceGetType(source) as String?,
       type == "public.jpeg" || type == "public.heic",
       CGImageSourceGetCount(source) == 1,
       let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let width = properties[kCGImagePropertyPixelWidth] as? Int,
       let height = properties[kCGImagePropertyPixelHeight] as? Int,
       min(width, height) > 0, Double(max(width, height)) / Double(min(width, height)) <= 3,
       let decoder = ImageDecoders.Default(context: context),
       let thumbnail = try? decoder.decode(data) {
      return thumbnail
    }
    var request = context.request
    request.thumbnail = nil
    let fallback = ImageDecodingContext(request: request, data: data, previewPolicy: .disabled,
      isAnimatedImageParsingEnabled: context.isAnimatedImageParsingEnabled)
    guard let decoder = ImageDecoders.Default(context: fallback) else { throw ImageDecodingError.unknown }
    return try decoder.decode(data)
  }
}

// MARK: - TiebaNuke

public enum TiebaNuke {
  // MARK: 常量

  /// 贴吧图床防盗链必需的 Referer（全 App 唯一值；改动前先核对图床要求）。
  public static let referer = "https://tieba.baidu.com/"

  /// 磁盘缓存默认上限：400MB（沿用旧实现 maxDiskSize 默认档 + 原生缩略图上限）。
  public static let defaultDiskLimitBytes = 400 * 1024 * 1024

  /// 内存缓存上限调整的串行后台队列：Nuke 的 `ImageCache.costLimit` setter 内部会
  /// 同步执行一次 LRU trim（Vendor/Nuke/Caching/Cache.swift 的 `didSet { _trim() }`），
  /// 因此不能在「设置 → 缓存上限」滑块的主线程回调里直接写；串行队列同时保证连续
  /// 滑动的多次上限按顺序落盘，后一次覆盖前一次，不会乱序回退。
  private static let cacheLimitQueue = DispatchQueue(
    label: "com.tiebalite.nuke.cache-limits",
    qos: .utility
  )

  /// 主线程连续滑块的上限合并槽：只保留最后一次目标值，并只挂一条延迟任务。
  /// 拖动结束 80ms 后统一写一次 `costLimit`（Nuke setter 内置一次 trim），
  /// 避免每一格滑块都触发一轮整缓存 LRU 清扫。
  private struct PendingCacheLimit {
    var bytes: Int
    var scheduled: Bool
  }

  private static let pendingCacheLimit = TiebaMutex<PendingCacheLimit?>(nil)
  private static let cacheLimitDebounce: TimeInterval = 0.08

  // MARK: 渐进解码 / 网络闸门 / 生命周期（查看器大图与预取共用）

  /// 请求 userInfo 标记：只有带此标记的请求才允许渐进解码/预览（查看器大图）。
  /// 列表缩略图不带标记 → delegate 关闭预览且中途不建解码器，滚动不付增量解码 CPU。
  static let progressiveDecodingKey = ImageRequest.UserInfoKey(
    "com.tiebalite.progressive-decoding"
  )

  /// 请求 userInfo 标记：调用方已自行决定允许在昂贵链路（蜂窝/热点）上做预取
  /// （目前只有查看器相邻页预取：昂贵链路只保 ±1）。仅解除 delegate 的昂贵网络
  /// 拦截，仍受前后台、在线、低数据模式与取消约束；不参与缓存/任务键。
  private static let allowExpensivePrefetchKey = ImageRequest.UserInfoKey(
    "com.tiebalite.allow-expensive-prefetch"
  )

  /// 给预取请求打上「调用方允许昂贵网络」标记（副本不影响缓存键）。
  static func allowingExpensiveNetworkPrefetch(_ request: ImageRequest) -> ImageRequest {
    var copy = request
    var info = request.userInfo
    info[allowExpensivePrefetchKey] = true
    copy.userInfo = info
    return copy
  }

  static func progressiveRequest(_ request: ImageRequest) -> ImageRequest {
    var copy = request
    var info = request.userInfo
    info[progressiveDecodingKey] = true
    copy.userInfo = info
    return copy
  }

  static func isProgressiveRequest(_ request: ImageRequest) -> Bool {
    (request.userInfo[progressiveDecodingKey] as? Bool) == true
  }

  /// App 是否在前台（后台通知驱动，任意线程可读）。
  private static let appIsActive = TiebaMutex<Bool>(true)

  /// 一次性注册前后台通知；由 pipeline delegate 初始化触发。
  private static let lifecycleObserversInstalled: Void = {
    // 原始常量名直接构造 Notification.Name：TiebaNuke 的静态初始化是非隔离上下文，
    // 不读 @MainActor 的 UIApplication 类属性（Swift 6 严格并发）。
    let center = NotificationCenter.default
    center.addObserver(
      forName: Notification.Name("UIApplicationDidEnterBackgroundNotification"),
      object: nil,
      queue: nil
    ) { _ in
      appIsActive.withLock { $0 = false }
      stopSpeculativeLoads()
    }
    center.addObserver(forName: Notification.Name("TiebaPerformanceStateDidChange"), object: nil, queue: nil) { _ in
      let snapshot = TiebaPerformanceCenter.currentSnapshot()
      if snapshot.actions.imagePrefetch >= .restricted || snapshot.lowPowerMode || snapshot.background {
        stopSpeculativeLoads()
      }
    }
    center.addObserver(
      forName: Notification.Name("UIApplicationWillEnterForegroundNotification"),
      object: nil,
      queue: nil
    ) { _ in
      appIsActive.withLock { $0 = true }
    }
  }()

  static func installLifecycleObservers() {
    _ = lifecycleObserversInstalled
  }

  static var isAppActive: Bool {
    appIsActive.withLock { $0 }
  }

  /// 预取 / GIF 探测 / 后台重试的统一点子闸门：前台 + 非低电量 + 已联网
  /// + 非昂贵（蜂窝/热点）+ 非低数据模式。可见展示请求不走这条闸门。
  static var allowsOpportunisticNetworkWork: Bool {
    allowsPrefetchNetworkWork(allowExpensive: false)
  }

  private static func allowsPrefetchNetworkWork(allowExpensive: Bool) -> Bool {
    guard isAppActive else { return false }
    // 低电量模式：投机预取/探测让位于省电；当前页可见图的展示请求不受此闸门影响。
    guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
    // 热状态统一分级：serious 起停止一切投机预取与 GIF 探测（审计 §12）。
    guard TiebaPerformanceCenter.currentSnapshot().actions.imagePrefetch < .restricted
    else { return false }
    let network = TiebaNetworkMonitor.shared.snapshot()
    return network.isConnected && !network.isConstrained && (allowExpensive || !network.isExpensive)
  }

  /// delegate 按请求判断预取闸门：带昂贵网络标记的请求由调用方保证限流/前台状态。
  static func allowsPrefetchNetworkWork(for request: ImageRequest) -> Bool {
    let allowExpensive = (request.userInfo[allowExpensivePrefetchKey] as? Bool) == true
    return allowsPrefetchNetworkWork(allowExpensive: allowExpensive)
  }

  /// 内存缓存上限由磁盘上限推出（唯一一份公式：管线初始化 / 启动 / 设置页滑块共用）。
  ///
  /// 口径：磁盘/4，夹 32–96MB；低端机 CPU/内存都更紧，夹 24–64MB（只影响淘汰时机，
  /// 不改任何像素结果）。**这不是随手定的数**——内存层存的是**已解码位图**，
  /// 命中即零成本；动态页/吧页一屏就是几十张（图片带一行最多 9 张），只装得下一两屏
  /// 时往回滚必然重解（Nuke 的 cost = 位图字节数，带内一张小图约 0.3MB）。
  /// 旧口径 disk/16 夹 8–32MB（默认 400MB 磁盘 → 25MB）连一屏都装不满。
  /// 放大是安全的：内存告警会清两层缓存（见 TiebaAppBootstrap）。
  public static func memoryLimitBytes(forDiskBytes diskBytes: Int) -> Int {
    if isLowTierDevice {
      return min(max(diskBytes / 4, 24 * 1024 * 1024), 64 * 1024 * 1024)
    }
    return min(max(diskBytes / 4, 32 * 1024 * 1024), 96 * 1024 * 1024)
  }

  // MARK: 设备分级（解码尺寸 / 缓存档位）

  /// 设备档位：CPU 核数 < 4 视为低端。
  ///
  /// 为什么用 TiebaDeviceMetrics.performance 这个信号：它是本仓唯一 **nonisolated** 的整档设备事实
  /// （sysctl hw.ncpu >= 4），不碰 UIScreen.main（iOS 26 起 @MainActor 且已弃用）。管线是 static let
  /// 惰性初始化的，初始化表达式在 nonisolated 上下文里求值 —— 用屏幕尺寸分级会把整条管线逼成
  /// @MainActor，代价远大于收益。
  /// （TiebaDeviceMetrics 按判据三问保留：TiebaNuke 的解码分级是它的真实消费者。）
  private static let isLowTierDevice = !TiebaDeviceMetrics.performance.isGraphicallyCapable

  /// 单边解码像素上限（**护栏，不是常规下采样**）。
  ///
  /// 口径：低端机 3072px，其余 4096px。接线前逐个核对了全部调用方的实参，最大 ≈ 1600px
  /// （TiebaForumRulesViewController.imageMaxPixel = (视图宽-64)×scale；TiebaPostRowView =
  /// max(bounds.width,320)×scale；头像/表情 20–132px；TiebaKindListView = max(height,columnWidth)×scale），
  /// 因此**这个上限对现有调用方一律不生效，图片显示结果逐像素不变**。它只为「将来有人传进 4000px
  /// 级目标」兜底：那种图会解码成超大位图并整块上传纹理，低端机上直接触发内存告警。
  public static var maxDecodePixelSize: CGFloat {
    self.isLowTierDevice ? 3072.0 : 4096.0
  }

  /// 按 maxDecodePixelSize 等比收口（保持宽高比；只在上限之上才生效，否则原样返回）。
  static func clampedDecodePixelSize(_ size: CGSize) -> CGSize {
    let longest = max(size.width, size.height)
    let limit = self.maxDecodePixelSize
    guard longest > limit, longest > 0 else { return size }
    let factor = limit / longest
    return CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
  }

  /// 内存缓存条目数上限：低端机 240，其余 400（一屏列表图片 + 头像 + 相邻屏余量）。
  /// [接线] 原来是常量 400。分级只影响淘汰时机，不影响任何像素结果。
  public static var defaultMemoryCountLimit: Int {
    self.isLowTierDevice ? 240 : 400
  }

  /// DataCache 目录名（位于 Library/Caches 下：系统可回收；clearCaches 清它，
  /// 删整个 Caches 目录的清理路径也会一并覆盖）。
  public static let diskCacheName = "com.tiebalite.nuke"

  // MARK: 共享管线（全 App 唯一）

  /// 图片请求共用的 DataLoader（管线与 GIF 探测共用同一个 URLSession 连接池）。
  ///
  /// [B6] GIF 探测原来自己开一个 `URLSessionConfiguration.ephemeral` 会话：那是
  /// 独立连接池 + 空 TLS 缓存，首屏每张动图判定都要重做 TLS 握手，与图片下载抢
  /// 带宽（perf.txt 第 147–167 行）。改由这里统一建一条，`pipeline` 与探测共用：
  /// 同 host 复用已建立的 HTTP/2 连接与 TLS session ticket。
  private static let sharedImageDataLoader: DataLoader = makeHeaderInjectingDataLoader()

  /// 全 App 共享管线：Referer 注入 + 内存/磁盘上限对齐旧设置。
  ///
  /// 结构（均有文档依据）：
  /// - 磁盘层用 DataCache（cache-layers.md「Aggressive Disk Cache」）：
  ///   忽略 Cache-Control 的持久 LRU；`dataCachePolicy = .storeOriginalData`：
  ///   只存服务端下发的**原始字节**（对无处理器/有处理器的请求都存），保存/分享
  ///   的无处理器 loadData 因此仍能命中展示请求落下的原图数据（`.automatic` 只给
  ///   无处理器请求存原始字节，保存路径必然二次全量下载，2026-09-13 修复）。
  ///   [B6] 从 `.storeAll` 改到 `.storeOriginalData`：后者**不再**把处理器产物
  ///   （Resize / RoundedCorners 后的解码图）重新编码写盘——Nuke 对处理请求只
  ///   做 `storeEncodedImage=false`，省掉每张图一次 CPU 编码 + 一份更大的 PNG。
  ///   上限 400MB 仍然生效。
  /// - 手动启用 DataCache 时必须关掉原生 URLCache（cache-layers.md 明确要求），
  ///   这里由 makeHeaderInjectingDataLoader() 里 `urlCache = nil` 完成。
  /// - 内存层 ImageCache 存**已解码**位图（performance-guide），所以必须配
  ///   合 resizeProcessor 做目标尺寸下采样，不能全尺寸解码。
  public static let pipeline: ImagePipeline = {
    let dataLoader = sharedImageDataLoader
    let imageCache = ImageCache(
      costLimit: min(memoryLimitBytes(forDiskBytes: defaultDiskLimitBytes), TiebaPerformanceCenter.currentSnapshot().budget.staticImageBytes),
      countLimit: defaultMemoryCountLimit
    )
    let dataCache = try? DataCache(name: diskCacheName)
    dataCache?.sizeLimit = defaultDiskLimitBytes
    // ⚠️ 磁盘图片缓存**没有 TTL**（vendored Nuke 14 的 DataCache 只有容量上限，
    // 淘汰是纯 LRU；sweepInterval 只是"多久跑一次 LRU 清扫"）。想限制图片寿命
    // 就得降 sizeLimit，别指望过期时间——这里是唯一改动点。

    var configuration = ImagePipeline.Configuration(dataLoader: dataLoader)
    configuration.dataCache = dataCache
    configuration.imageCache = imageCache
    // [B6] 见上方 pipeline 注释：只存原始字节，不再把处理器产物编码写盘。
    configuration.dataCachePolicy = .storeOriginalData
    // 渐进解码全局开启，但由 delegate 的 previewPolicy / imageDecoder 按请求
    // userInfo 标记白名单放行（仅查看器大图）：列表缩略图仍不产生预览、不建增量
    // 解码器，滚动期 CPU 开销保持在关闭时的量级；预览帧不进内存缓存，避免低清帧
    // 污染后续展示命中。
    configuration.isProgressiveDecodingEnabled = true
    configuration.progressiveDecodingInterval = 0.3
    configuration.isStoringPreviewsInMemoryCache = false
    // Nuke 14 新默认：解码时解析动画元数据、并用 prepareForDisplay 保留 10-bit 色深
    // （Nuke 13 为 OFF）。本仓 GIF 播放器直接吃 container.data，不需要动画解析结果；
    // 显式保持旧版的 8-bit 输出口径与内存占用。
    configuration.isAnimatedImageParsingEnabled = false
    configuration.isUsingPrepareForDisplay = false

    return ImagePipeline(
      configuration: configuration,
      delegate: TiebaNukePipelineDelegate(dataLoader: dataLoader)
    )
  }()

  // MARK: 预取器

  /// 供原生列表/浏览器共用的预取器工厂（每个屏幕一个实例；预取器释放时自动
  /// 取消未完成任务，见 prefetching.md）。
  ///
  /// 预取请求必须与展示侧同 URL + 同处理器：缓存键逐字节一致才会命中。
  /// Nuke 的 ImagePrefetcher 自带按 request 键去重、跳过已缓存项，并在 pipeline
  /// 内与展示请求合并；这里只负责把整批预取压到 veryLow，让可见图请求（默认
  /// normal）在任务队列/网络调度上自然优先。列表的甩动闸门仍在调用方，未改动。
  public static func makePrefetcher() -> ImagePrefetcher {
    makePrefetcher(priority: .veryLow)
  }

  private struct WeakPrefetcher: Sendable {
    weak var value: ImagePrefetcher?
  }
  private static let prefetchers = TiebaMutex<[WeakPrefetcher]>([])

  static func stopSpeculativeLoads() {
    TiebaNukePipelineDelegate.cancelAllPrefetchRetries()
    let active = prefetchers.withLock { $0.compactMap(\.value) }
    for prefetcher in active { prefetcher.stopPrefetching() }
  }

  static func prefetchLimit(_ normal: Int) -> Int {
    switch TiebaPerformanceCenter.currentSnapshot().actions.imagePrefetch {
    case .normal: return normal
    case .reduced: return (normal + 1) / 2
    case .restricted, .paused: return 0
    }
  }

  /// 显式优先级版本：慢滑窗口可用 .low，静止预取可用 .veryLow；缓存键与展示侧
  /// 一致，不因优先级不同而改变。
  public static func makePrefetcher(priority: ImageRequest.Priority) -> ImagePrefetcher {
    let prefetcher = ImagePrefetcher(
      pipeline: pipeline,
      destination: .memoryCache,
      // [接线] 低端机串行预取（1 条），其余 2 条：并发解码是内存峰值的主要来源，
      // 低端机 CPU 核数少、内存也小，降并发只影响预取速度，不影响已显示的任何像素。
      maxConcurrentRequestCount: self.isLowTierDevice ? 1 : 2
    )
    prefetcher.priority = priority
    prefetchers.withLock {
      $0.removeAll { $0.value == nil }
      $0.append(WeakPrefetcher(value: prefetcher))
    }
    return prefetcher
  }

  /// 页面快照首图预取：只预取原始字节到 Nuke DataCache，不套处理器、不塞全尺寸
  /// 位图内存。展示请求带处理器时，Nuke 会先递归查无处理器 request 的磁盘数据，
  /// 因此这份 raw data 可被实际展示复用；若已有同图数据则直接命中/去重，不重复
  /// 下载。缓存键/处理器参数完全不变。
  public static func prefetchFirstImageData(urls: [URL]) {
    guard allowsOpportunisticNetworkWork else { return }
    var seen = Set<URL>()
    let unique = urls.map(secureURL).filter { seen.insert($0).inserted }.prefix(prefetchLimit(12))
    guard unique.isEmpty == false else { return }
    firstImageDataPrefetcher.startPrefetching(with: Array(unique))
  }

  /// 生命周期跟随进程的 raw-data prefetcher：ImagePrefetcher 释放会取消在途任务，
  /// 所以不能为每次快照临时 new 一个。destination=.diskCache 表示只下载字节并写
  /// DataCache，不做解码/下采样。
  private static let firstImageDataPrefetcher: ImagePrefetcher = {
    let prefetcher = ImagePrefetcher(
      pipeline: pipeline,
      destination: .diskCache,
      maxConcurrentRequestCount: 2
    )
    prefetcher.priority = .veryLow
    prefetchers.withLock { $0.append(WeakPrefetcher(value: prefetcher)) }
    return prefetcher
  }()

  // MARK: 下采样

  /// 处理器/选项缓存键：同一组像素尺寸复用同一个不可变处理器实例，避免每次
  /// 行配置都 new Resize（列表滚动一屏几十次，且重复实例让 Nuke 的 hashableIdentifier
  /// 比较失去指针相等捷径）。键用精确像素位模式，保证显示结果与缓存键逐字节不变。
  private struct ProcessorCacheKey: Hashable {
    let kind: UInt8
    let widthBits: UInt64
    let heightBits: UInt64

    init(kind: UInt8, size: CGSize) {
      self.kind = kind
      self.widthBits = Double(size.width).bitPattern
      self.heightBits = Double(size.height).bitPattern
    }
  }

  private static let processorCache = TiebaMutex<[ProcessorCacheKey: any ImageProcessing]>([:])
  private static let optionsCache = TiebaMutex<[String: ImageLoadingOptions]>([:])

  private static func cachedProcessor(
    kind: UInt8,
    size: CGSize,
    make: () -> any ImageProcessing
  ) -> any ImageProcessing {
    let key = ProcessorCacheKey(kind: kind, size: size)
    return processorCache.withLock { cache in
      if let existing = cache[key] { return existing }
      if cache.count > 512 { cache.removeAll(keepingCapacity: true) }
      let created = make()
      cache[key] = created
      return created
    }
  }

  /// 按目标**像素**尺寸下采样（避免全尺寸解码；performance-guide「Downsample Images」）。
  ///
  /// 语义（ImageProcessors.Resize，见 image-processing.md / ImageProcessors.Resize）：
  /// - `unit: .pixels`：targetPixelSize 直接按像素解释，不再乘屏幕 scale；
  /// - `contentMode: .aspectFill`：等比缩放到至少填满目标尺寸（长边可能大于目标），
  ///   配合 crop: false 不裁切——列表 cover/contain 两种显示都只解码到"够用"；
  /// - `upscale: false`：小图不放大，避免二次重采样。
  public static func resizeProcessor(targetPixelSize: CGSize) -> any ImageProcessing {
    // [接线] 套一层设备护栏（见 maxDecodePixelSize）：现有实参都远低于上限，等于原样透传。
    let size = self.clampedDecodePixelSize(targetPixelSize)
    return cachedProcessor(kind: 2, size: size) {
      TiebaMetadataPreservingProcessor(
        base: ImageProcessors.Resize(
          size: size,
          unit: .pixels,
          contentMode: .aspectFill,
          crop: false,
          upscale: false
        )
      )
    }
  }

  /// resizeProcessor 的 "fit inside" 变体：长边 ≤ targetPixelSize（等比不裁切），
  /// 与 byPreparingThumbnail 语义一致。缩略图目标为方框时**不要**换回
  /// aspectFill——长图/横幅会被解成远超目标方框的位图。
  public static func fitProcessor(targetPixelSize: CGSize) -> any ImageProcessing {
    // [接线] 同 resizeProcessor：设备护栏，现有实参不触顶。
    let size = self.clampedDecodePixelSize(targetPixelSize)
    return cachedProcessor(kind: 3, size: size) {
      TiebaMetadataPreservingProcessor(
        base: ImageProcessors.Resize(
          size: size,
          unit: .pixels,
          contentMode: .aspectFit,
          crop: false,
          upscale: false
        )
      )
    }
  }

  /// 降采样语义：fill = aspectFill（长边可能超目标，配 crop:false 不裁切）；
  /// fit = aspectFit（长边 ≤ 目标）。方框目标（缩略图/头像）用 fit，否则长图
  /// 会被解成远超方框的位图。
  public enum Mode { case fill, fit }

  fileprivate static let listThumbnailKey = ImageRequest.UserInfoKey("com.tiebalite.list-thumbnail")

  static func listRequest(url: URL, maxPixel: CGFloat, mode: Mode = .fit) -> ImageRequest {
    var request = ImageRequest(url: secureURL(url))
    guard maxPixel.isFinite, maxPixel > 0 else { return request }
    let edge = max(1, maxPixel.rounded(.up))
    let size = clampedDecodePixelSize(CGSize(width: edge, height: edge))
    request.processors = [mode == .fit ? fitProcessor(targetPixelSize: size) : resizeProcessor(targetPixelSize: size)]
    request.thumbnail = .init(size: size, unit: .pixels, contentMode: mode == .fit ? .aspectFit : .aspectFill)
    request.userInfo[listThumbnailKey] = true
    return request
  }

  /// 显示档处理器（aspectFill 视图专用）：按视图**精确显示尺寸**下采样，**保留完整
  /// 构图**（aspectFill 缩放、crop:false，按短边对齐视图框）。只做这一件事：
  ///   - 旧口径是"正方形上界 + crop:false"，横图/长图会被解成远超显示尺寸的
  ///     位图（长图可达 4 倍像素），滚动时新图的解码与纹理上传成倍放大；
  ///   - 12-03 起又去掉了 `crop: true`：裁切位图会被查看器转场当首帧，导致"先放大
  ///     裁切图、完整图到了四周突然多出来"。现在位图 = 整张图按短边下采样，列表
  ///     视图 `.scaleAspectFill` 只显示其中可见部分（视觉与原先逐像素一致），
  ///     但转场可以复用完整构图。极端长图兜底见 `TiebaAspectPreservingDisplayResize`。
  ///
  /// [B6] 圆角不再烘焙进位图。原来在 resize 之后串一个 `ImageProcessors.RoundedCorners`：
  ///   1. 它要 CPU 重绘整张位图（每张图一次）——Nuke 的处理器流水线是串行的，
  ///      首屏十几张图叠起来非常可观（perf.txt 第 147–167 行）；
  ///   2. 它把处理器链的缓存键带上圆角参数：列表预取用一套圆角、展示/进帖用另一套
  ///      时键就对不上（预取白做）；而且圆角属于**视图层**的事，不该进图片缓存键。
  /// 圆角改由视图层做（layer.cornerRadius + clipsToBounds，GPU 合成，无 CPU 重绘，
  /// 这也是 D1 队接线的前提）。`cornerRadius` 参数为源码兼容保留、不再参与处理：
  /// 调用方按现签名传值即可，传 0 与不传等价。
  /// 视图侧只用 contentMode = .scaleAspectFill（可见区域与原先裁切位图逐像素等价）；
  /// aspectFit 视图不要用这个处理器（会被 .scaleAspectFill 裁掉可见部分）。
  public static func displayProcessor(
    targetSize: CGSize,
    cornerRadius: CGFloat,
    scale: CGFloat
  ) -> any ImageProcessing {
    let pixel = CGSize(
      width: max((targetSize.width * scale).rounded(), 1),
      height: max((targetSize.height * scale).rounded(), 1)
    )
    return cachedProcessor(kind: 0, size: pixel) {
      TiebaMetadataPreservingProcessor(
        base: TiebaAspectPreservingDisplayResize(pixelSize: pixel)
      )
    }
  }

  /// 视图加载的 options 组装：全 App 只有这一处知道「哪条管线 + 哪个降采样处理器
  /// + 要不要淡入」。调用点直接交给 NukeExtensions.loadImage(with:options:into:)。
  /// maxPixel ≤ 0 = 不下采样（大图档）。
  public static func options(
    maxPixel: CGFloat,
    mode: Mode = .fill,
    transition: Bool = false
  ) -> ImageLoadingOptions {
    let size = CGSize(width: maxPixel, height: maxPixel)
    let processor: (any ImageProcessing)? = maxPixel > 0
      ? (mode == .fit ? fitProcessor(targetPixelSize: size) : resizeProcessor(targetPixelSize: size))
      : nil
    return options(processor: processor, transition: transition)
  }

  /// 处理器直给版（显示档处理器见 displayProcessor；两处共用同一条管线口径）。
  public static func options(
    processor: (any ImageProcessing)?,
    transition: Bool = false
  ) -> ImageLoadingOptions {
    // issue #11：图片"闪一下"/进帖图片二次渲染。淡入动画是唯一的显示层动效，
    // 设置里可关（imageFadeIn 默认开）；关闭后图片就绪即直接上屏，不再 0.2s 渐变。
    // Reduce Motion（减弱动态效果）下强制关闭淡入，不额外等待动画时长。
    let reduceMotion = TiebaReduceMotion.isEnabled
    let fadeIn =
      transition && !reduceMotion
      && TiebaPreferenceSnapshot.bool("imageFadeIn", default: true)
    let key =
      "\(processor?.identifier ?? "nil")#\(transition ? 1 : 0)#\(fadeIn ? 1 : 0)#\(reduceMotion ? 1 : 0)"
    return optionsCache.withLock { cache in
      if let existing = cache[key] { return existing }
      if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
      var options = ImageLoadingOptions()
      options.pipeline = pipeline
      options.transition = fadeIn ? .fadeIn(duration: 0.2) : nil
      options.isProgressiveRenderingEnabled = false
      if let processor {
        options.processors = [processor]
      }
      cache[key] = options
      return options
    }
  }

  // 一步式加载（`TiebaNuke.load(into:…)`）已删除：视图加载统一走 NukeExtensions（换图先取消在途请求、
  // isPrepareForReuseEnabled 清旧图、过渡动画、视图释放自动取消）；手写版漏过「复用行重放淡入、换图不取消旧请求」。

  // MARK: 工具

  /// http:// → https://（ATS 禁止明文 HTTP；与旧实现同一策略）。
  /// 其余 scheme（file/data/…）原样返回。
  public static func secureURL(_ url: URL) -> URL {
    guard url.scheme?.lowercased() == "http",
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url
    }
    components.scheme = "https"
    return components.url ?? url
  }

  // MARK: GIF 三档（判定 / 显示 / 播放）

  // 实测口径（2026-10-05，线上探针逐档下载比对；**推翻了 10-03 的改写方案**）：
  // - 服务端对 GIF **没有任何元数据标记**：Media.type=3 与普通图相同、URL 全 .jpg
  //   后缀；判定只能靠响应字节/HEAD 的 Content-Type。
  // - 图床的变换段（`forum/<enc params>/sign=…`）**与 sign 严格绑定，客户端一律
  //   不许改写**：任何改写（含"去掉 g=0"）都会被 CDN 打回一张 4.2KB 的贴吧 logo
  //   占位图（实测 d5f0/caca/ae3b 三组 sign × 全部改写组合，无一例外）。
  // - 服务端下发的字段本身就是正确的三档，原样使用即可：
  //   帖页 cdn_src=静态压缩档（真首帧，几十 KB）· big_cdn_src=动图档（no-g，GIF
  //   字节）· origin_src=原图；动态页 big_pic=静态档 · src_pic=动图档 · origin_pic。
  //   （CDN 对 GIF 不重采样：动图各档字节相同，原样用最小档。）
  // - HEAD 动图档返回 Content-Type: image/gif——零字节下载即可判定。
  // 消费口径：卡片显示静态档 + HEAD 判角标；进帖/查看器拉动图档播放；「查看原图」
  // 走 originSrc（GIF 与原图同字节，命中缓存秒切）。

  /// 探测结果缓存（会话级内存表 + 小 KV 持久化，≤512 条 / 7 天过期，见下方
  /// 「GIF 探测结论持久化」段；冷启动首探时把磁盘结论合并回内存）。
  ///
  /// [接线 2026-10-05] 原为 `nonisolated(unsafe) static var` + NSLock。该写法属于 Swift 6 绕过
  /// （人工声明「这块全局可变状态是安全的」，编译器不再检查）。改成 `TiebaMutex` 包裹
  /// （跨版本 shim，见 Core/TiebaMutex.swift；标准库 Mutex 是 iOS 18+）：
  /// 同样的字典，但互斥由运行时对象保证，`Sendable` 由编译器校验，`nonisolated(unsafe)` 消失。
  private static let gifProbeResults = TiebaMutex<[URL: GIFProbeEntry]>([:])

  /// 一条探测结论 + 写入时刻（毫秒）。
  private struct GIFProbeEntry: Sendable {
    let value: Bool
    let at: Int64
  }

  /// 落盘形状（JSON 键 = URL 绝对串；字段短名控体积，512 条约 40KB）。
  private struct GIFProbeRecord: Codable {
    let v: Bool
    let at: Int64
  }

  private static let gifProbeKVKey = "@tiebalite:gif_probe_v1"
  private static let gifProbeMaxEntries = 512
  private static let gifProbeExpiry: Int64 = 7 * 24 * 60 * 60 * 1000

  /// 零流量 GIF 判定：HEAD 看 Content-Type，头不明确时退到前 6 字节魔数。
  /// 探测目标必须是**动图档 URL**（帖页 big_cdn_src / 动态页 src_pic，服务端原样
  /// 字段，绝不能改写）——显示档对同一张 GIF 有 60% 是 g=0 静态 JPEG（线上取证见
  /// docs/uikit-migration/41-*），对它做 HEAD 必然漏判。失败（网络错/非 http(s)）
  /// 返回 nil 不缓存，下次再试；结论缓存整个会话。
  public static func probeGIF(_ url: URL) async -> Bool? {
    // 冷启动读回磁盘结论（只读一次、在后台 Task 里；首探多等一个 DB 读，省一批 HEAD）。
    await ensureGIFProbeResultsLoaded()
    if let cached = gifProbeResults.withLock({ $0[url]?.value }) { return cached }
    // 原始字节已经在内存/磁盘缓存里（展示档/原图档下载过）：直接嗅魔数，省一次 HEAD。
    if let cachedState = cachedGIFState(for: url) {
      recordGIFProbe(url, isGIF: cachedState)
      return cachedState
    }
    // 失败（超时/断网/头不可信）短 TTL 内不重复打点：滚动/重配每屏几十次 HEAD 会放大成风暴。
    if isGIFProbeBackedOff(url) { return nil }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.hasPrefix("http") == true else { return nil }
    // 单飞：同一 URL 的在途探测共享一个 Task（见 gifProbeInFlight 的理由）。
    // 代次在发起时快照：内存告警清空后，旧探测回来不能再把结论写回内存/磁盘。
    let epoch = gifProbeEpoch.withLock { $0 }
    let task = gifProbeInFlight.withLock { state -> Task<Bool?, Never> in
      if let existing = state.flights[url] { return existing.task }
      state.nextToken &+= 1
      let token = state.nextToken
      let created = Task<Bool?, Never> {
        let result = await performGIFProbe(url, epoch: epoch)
        if result == nil { noteGIFProbeFailure(url, expectedEpoch: epoch) }
        // 只清自己那一格：同 URL 的后来者拿到的是同一个 Task，不会插进来；
        // 内存告警清表后即使新探测已占位，也不会被旧任务误删。
        gifProbeInFlight.withLock { state in
          if state.flights[url]?.token == token { state.flights[url] = nil }
        }
        return result
      }
      state.flights[url] = GIFProbeFlight(token: token, task: created)
      return created
    }
    return await task.value
  }

  /// 列表侧 GIF 探测（帖子行 / 信息流角标）：先读会话/磁盘缓存结论（离线也能用
  /// 已缓存结果），再走网络闸门 + 全局并发上限（最多 2 个在途 HEAD），避免一屏
  /// 图片同时抢连接/流量。查看器路径仍用 probeGIF（不受列表闸门限制）。
  static func probeGIFForList(_ url: URL) async -> Bool? {
    await ensureGIFProbeResultsLoaded()
    if let cached = gifProbeResults.withLock({ $0[url]?.value }) { return cached }
    if let cachedState = cachedGIFState(for: url) { return cachedState }
    if isGIFProbeBackedOff(url) { return nil }
    guard allowsOpportunisticNetworkWork else { return nil }
    await gifProbeLimiter.acquire()
    guard !Task.isCancelled, allowsOpportunisticNetworkWork else {
      await gifProbeLimiter.release()
      return nil
    }
    guard let lease = TiebaWorkBudget.acquire("probe") else {
      await gifProbeLimiter.release()
      return nil
    }
    let result = await probeGIF(url)
    lease.release()
    await gifProbeLimiter.release()
    return result
  }

  static func firstGIFURLForList(among candidates: [URL?]) async -> URL? {
    var seen = Set<URL>()
    for candidate in candidates {
      guard !Task.isCancelled else { return nil }
      guard let url = candidate, seen.insert(url).inserted else { continue }
      if await probeGIFForList(url) == true { return url }
    }
    return nil
  }

  /// 列表 GIF 探测并发闸门（actor 串行化等待队列）。
  private actor GIFProbeLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
      self.limit = limit
    }

    func acquire() async {
      if active < limit {
        active += 1
        return
      }
      await withCheckedContinuation { continuation in
        waiters.append(continuation)
      }
    }

    func release() {
      if waiters.isEmpty {
        active = max(active - 1, 0)
      } else {
        let next = waiters.removeFirst()
        next.resume()
      }
    }
  }

  private static let gifProbeLimiter = GIFProbeLimiter(limit: 2)

  /// 缓存原始字节里的 GIF 判定：nil = 没有缓存数据；true = 缓存字节是 GIF；
  /// false = 有缓存但明确不是 GIF（HEAD 结论可跳过）。
  static func cachedGIFState(for url: URL) -> Bool? {
    let request = ImageRequest(url: secureURL(url))
    if let container = pipeline.cache[request] {
      if isGIFContainer(container) { return true }
      if let type = container.type, type != .gif { return false }
    }
    guard let data = pipeline.cache.cachedData(for: request) else { return nil }
    return data.starts(with: [0x47, 0x49, 0x46, 0x38])
  }

  /// 探测失败（nil：超时/断网/头不可信）的内存退避：短 TTL 内不再发 HEAD，
  /// 避免滚动/重配把同一张图反复探测成风暴；TTL 到期后允许再试。
  private static let gifProbeBackoff = TiebaMutex<[URL: Int64]>([:])
  private static let gifProbeFailureTTL: Int64 = 30_000

  private static func isGIFProbeBackedOff(_ url: URL) -> Bool {
    let now = TiebaPageCache.nowMilliseconds()
    return gifProbeBackoff.withLock { backoff in
      if let until = backoff[url], until > now { return true }
      if backoff[url] != nil { backoff.removeValue(forKey: url) }
      return false
    }
  }

  private static func noteGIFProbeFailure(_ url: URL, expectedEpoch: UInt64) {
    let until = TiebaPageCache.nowMilliseconds() + gifProbeFailureTTL
    gifProbeEpoch.withLock { epoch in
      guard epoch == expectedEpoch else { return }
      gifProbeBackoff.withLock { backoff in
        if backoff.count > 256 { backoff.removeAll(keepingCapacity: true) }
        backoff[url] = until
      }
    }
  }

  /// 在途探测（单飞表）。为什么必须单飞：一帖 25 张动图会被三条路径分别探测
  ///（信息流卡片角标 / 帖子行 / 查看器），而 nil 结论（超时、头不可信、非 http）
  /// 按设计**不缓存**、下次重新布局又会再来一轮 —— 没有单飞时同一个 URL 会被并发探
  /// 2~3 次，几十条重复 HEAD 挤在 URLSession 的每主机连接数（6）上排队，
  /// 越靠后的探测回来得越晚（用户观感："越往后越探不出来"）。
  private struct GIFProbeFlight: Sendable {
    let token: UInt64
    let task: Task<Bool?, Never>
  }

  private struct GIFProbeInFlightState: Sendable {
    var nextToken: UInt64 = 0
    var flights: [URL: GIFProbeFlight] = [:]
  }

  private static let gifProbeInFlight = TiebaMutex<GIFProbeInFlightState>(.init())

  /// GIF 探测代次：内存告警清空结果时 +1，作废清理前发出的在途探测/磁盘回填。
  private static let gifProbeEpoch = TiebaMutex<UInt64>(0)

  /// 真探测：HEAD 看 Content-Type，头不明确时退到前 6 字节魔数。
  private static func performGIFProbe(_ url: URL, epoch: UInt64) async -> Bool? {
    var request = URLRequest(url: url)
    request.httpMethod = "HEAD"
    request.networkServiceType = .responsiveData
    request.timeoutInterval = probeTimeout
    request.setValue(referer, forHTTPHeaderField: "Referer")
    TiebaPerformanceMetrics.shared.increment("probe.head")
    guard let reply = await probeReply(for: request) else { return nil }
    let contentType = reply.contentType
    if contentType.contains("image/gif") {
      recordGIFProbe(url, isGIF: true, expectedEpoch: epoch)
      return true
    }
    // 头"不是 gif"分两种：明确是别的图片类型（可信，直接判否）；缺失/octet-stream/
    // 非 image/*（不可信——CDN 换头、占位图、代理都可能这样）→ 取前几字节看魔数。
    // 为什么只在这种情况才多花一次 Range GET：正常图片类型下 HEAD 与 GET 的
    // Content-Type 实测 116/116 一致（线上取证），没必要给每张静图加一次请求。
    let headerIsConclusive = contentType.hasPrefix("image/")
      && !contentType.contains("octet-stream")
    if headerIsConclusive {
      recordGIFProbe(url, isGIF: false, expectedEpoch: epoch)
      return false
    }
    guard !Task.isCancelled else { return nil }
    TiebaPerformanceMetrics.shared.increment("probe.range")
    guard let isGIF = await sniffGIFMagic(url) else { return nil }
    recordGIFProbe(url, isGIF: isGIF, expectedEpoch: epoch)
    return isGIF
  }

  // MARK: - GIF 探测结论持久化（跨冷启动，≤512 条 / 7 天过期）

  /// 去抖落盘状态：`scheduled` 已有排队任务；`dirty` 排队期间又有新结论（写完再排一次）；
  /// `generation` 用于内存告警清空后**作废**排队中的写回（否则 1.5s 后会把空表写进磁盘）。
  private struct GIFProbePersistState: Sendable {
    var scheduled = false
    var dirty = false
    var generation = 0
  }

  private static let gifProbePersistState = TiebaMutex<GIFProbePersistState>(.init())

  /// 冷启动只读一次：首次探测前把磁盘结论合并进内存表（读取在后台 Task，不占主线程）。
  private static let gifProbeLoadTask = TiebaMutex<Task<Void, Never>?>(nil)

  private static func ensureGIFProbeResultsLoaded() async {
    let epoch = gifProbeEpoch.withLock { $0 }
    let task = gifProbeLoadTask.withLock { state -> Task<Void, Never>? in
      if let existing = state { return existing }
      let created = Task<Void, Never> { loadGIFProbeResults(expectedEpoch: epoch) }
      state = created
      return created
    }
    await task?.value
  }

  private static func loadGIFProbeResults(expectedEpoch: UInt64) {
    guard let text = TiebaKvStore.shared.get(key: gifProbeKVKey),
          let data = text.data(using: .utf8),
          let records = try? JSONDecoder().decode([String: GIFProbeRecord].self, from: data)
    else { return }
    let now = TiebaPageCache.nowMilliseconds()
    var loaded: [URL: GIFProbeEntry] = [:]
    loaded.reserveCapacity(records.count)
    for (string, record) in records {
      guard let url = URL(string: string), record.at > 0,
            now - record.at <= gifProbeExpiry
      else { continue }
      loaded[url] = GIFProbeEntry(value: record.v, at: record.at)
    }
    guard !loaded.isEmpty else { return }
    // 读盘期间可能已发生内存告警清空：代次不符直接丢弃，不能再回填。
    gifProbeEpoch.withLock { epoch in
      guard epoch == expectedEpoch else { return }
      gifProbeResults.withLock { results in
        // 内存里已有（本次会话刚探的）优先，不被旧磁盘结论覆盖。
        for (url, entry) in loaded where results[url] == nil { results[url] = entry }
        trimGIFProbeResultsLocked(&results)
      }
    }
  }

  /// 记一条探测结论（内存 + 异步落盘）。所有结论走这里，保证磁盘与内存同一份口径。
  private static func recordGIFProbe(_ url: URL, isGIF: Bool, expectedEpoch: UInt64? = nil) {
    let now = TiebaPageCache.nowMilliseconds()
    let recorded: Bool
    if let expectedEpoch {
      recorded = gifProbeEpoch.withLock { epoch in
        guard epoch == expectedEpoch else { return false }
        gifProbeResults.withLock { results in
          results[url] = GIFProbeEntry(value: isGIF, at: now)
          trimGIFProbeResultsLocked(&results)
        }
        return true
      }
    } else {
      gifProbeResults.withLock { results in
        results[url] = GIFProbeEntry(value: isGIF, at: now)
        trimGIFProbeResultsLocked(&results)
      }
      recorded = true
    }
    if recorded { scheduleGIFProbePersist() }
  }

  /// 超过上限按 `at` 淘汰最旧（512 条上限只为兜住尺寸，正常使用远达不到）。
  /// 只在真正溢出时线性找最旧一条，不再每次记录都 sort 全表。
  private static func trimGIFProbeResultsLocked(_ results: inout [URL: GIFProbeEntry]) {
    let overflow = results.count - gifProbeMaxEntries
    guard overflow > 0 else { return }
    for _ in 0..<overflow {
      guard let oldest = results.min(by: { $0.value.at < $1.value.at })?.key else { break }
      results.removeValue(forKey: oldest)
    }
  }

  /// 1.5s 去抖：列表连探几十张图只落一次盘；排队期间再有结论只标 `dirty`，写完后补一轮。
  private static func scheduleGIFProbePersist() {
    let scheduledGeneration = gifProbePersistState.withLock { state -> Int? in
      if state.scheduled {
        state.dirty = true
        return nil
      }
      state.scheduled = true
      return state.generation
    }
    guard let scheduledGeneration else { return }
    Task.detached(priority: .utility) {
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let snapshot = gifProbeResults.withLock { results in
        Dictionary(
          uniqueKeysWithValues: results.map {
            ($0.key.absoluteString, GIFProbeRecord(v: $0.value.value, at: $0.value.at))
          }
        )
      }
      let (isCurrent, needsAnotherPass) = gifProbePersistState.withLock { state -> (Bool, Bool) in
        state.scheduled = false
        let current = state.generation == scheduledGeneration
        let another = state.dirty
        state.dirty = false
        return (current, another)
      }
      if isCurrent { persistGIFProbeResults(snapshot) }
      if needsAnotherPass { scheduleGIFProbePersist() }
    }
  }

  private static func persistGIFProbeResults(_ records: [String: GIFProbeRecord]) {
    guard let data = try? JSONEncoder().encode(records),
          let text = String(data: data, encoding: .utf8)
    else { return }
    try? TiebaKvStore.shared.set(key: gifProbeKVKey, value: text)
  }

  /// 依序探测候选 URL，返回**第一个判定为动图**的 URL；全不命中 → nil。
  ///
  /// 为什么需要一条候选链（线上取证 2026-10-06，用户报的 p/11060036651 全量 29 图 /
  /// 25 张动图）：服务端对 GIF 没有任何元数据标记，判定只能看响应字节；而**显示档**
  /// （帖页 cdn_src 的 g=0 档）对其中 15/25 张返回的是静态 JPEG——只探显示档必然漏判；
  /// 动图档 big_cdn_src 与 原图档 origin_src 各自 25/25 命中（两者字节相同）。
  /// 候选由调用方按「有独立动图档就只探它，没有才补原图档」构造（见
  /// TiebaPostRowText.gifProbeCandidates / TiebaPhotoBrowserImageLoader.gifProbeCandidates）：
  /// 常态一张图只花一次 HEAD，不放大列表的探测流量。
  public static func firstGIFURL(among candidates: [URL?]) async -> URL? {
    var seen = Set<URL>()
    for candidate in candidates {
      guard !Task.isCancelled else { return nil }
      guard let url = candidate, seen.insert(url).inserted else { continue }
      if await probeGIF(url) == true { return url }
    }
    return nil
  }

  /// 前 6 字节魔数判定（"GIF8"）。HEAD 头不可信时的兜底：Range GET 只取几个字节，
  /// 失败返回 nil（调用方据此不缓存结论，下次重试）。
  /// 用流式 `bytes(for:)` 读够前缀立即取消任务：异常 CDN 忽略 Range 回 200 整包时
  /// 不会把整张图下载进内存（旧实现 `data(for:)` 会等整个响应体收完）。
  private static func sniffGIFMagic(_ url: URL) async -> Bool? {
    var request = URLRequest(url: url)
    request.networkServiceType = .responsiveData
    request.timeoutInterval = probeTimeout
    request.setValue(referer, forHTTPHeaderField: "Referer")
    request.setValue("bytes=0-5", forHTTPHeaderField: "Range")
    guard let prefix = await probePrefix(for: request, byteCount: 6),
          prefix.count >= gifMagicLength else { return nil }
    return prefix.starts(with: [0x47, 0x49, 0x46, 0x38])
  }

  private static let gifMagicLength = 4

  /// 单次前缀探测 + 硬超时竞速（与 probeReply 同口径）；返回前取消超时任务。
  private static func probePrefix(for request: URLRequest, byteCount: Int) async -> Data? {
    await withTaskGroup(of: Data?.self) { group in
      group.addTask { await fetchProbePrefix(request, byteCount: byteCount) }
      group.addTask {
        try? await Task.sleep(for: .seconds(probeTimeout))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  private static func fetchProbePrefix(_ request: URLRequest, byteCount: Int) async -> Data? {
    do {
      let (bytes, response) = try await sharedImageDataLoader.session.bytes(for: request)
      guard let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode) else { return nil }
      var data = Data()
      data.reserveCapacity(byteCount)
      for try await byte in bytes {
        data.append(byte)
        if data.count >= byteCount { break }
      }
      // 读够前缀就取消本任务：让底层 URLSessionDataTask 立即停止下载（Range 被忽略时尤其重要）。
      bytes.task.cancel()
      TiebaPerformanceMetrics.shared.increment("probe.prefixBytes", by: Double(data.count))
      return data
    } catch {
      return nil
    }
  }

  /// 一次探测请求的原始回复。只留判定要用的三样：URLResponse 不跨隔离域传。
  private struct ProbeReply: Sendable {
    let statusCode: Int
    let contentType: String
    let data: Data
  }

  /// 单次探测请求的硬超时（秒）。
  ///
  /// [B6] 为什么不能只靠 URLSession 超时：探测复用图片管线的 DataLoader 会话，
  /// 离线/网络切换时系统可能延迟请求；没有硬超时的话，单飞表会一直挂着一个
  /// 永不完成的 Task，之后同 URL 的探测全被它拖住。超时按"未知"（nil）返回、
  /// 不缓存结论，下次重新探测。
  private static let probeTimeout: TimeInterval = 8

  /// 探测请求 + 硬超时竞速：先完成者胜，另一个取消（取消 async data(for:) 会连带
  /// 取消底层 URLSessionTask，不会留下挂起的连接）。
  private static func probeReply(for request: URLRequest) async -> ProbeReply? {
    await withTaskGroup(of: ProbeReply?.self) { group in
      group.addTask { await fetchProbeReply(request) }
      group.addTask {
        try? await Task.sleep(for: .seconds(probeTimeout))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  /// 走图片管线自己的 URLSession（`sharedImageDataLoader.session`）：同 host 复用
  /// HTTP/2 连接与 TLS session ticket，不再单开 ephemeral 会话做重复握手。
  /// async `data(for:)` 是 task 级 completion 实现，不会触发会话级 data delegate
  ///（Nuke 的 _DataLoader 只登记自己创建的 task，别的请求进来会被它 cancel），
  /// 所以这里直接借用这个 session 是安全的。
  private static func fetchProbeReply(_ request: URLRequest) async -> ProbeReply? {
    guard let (data, response) = try? await sharedImageDataLoader.session.data(for: request),
          let http = response as? HTTPURLResponse else { return nil }
    return ProbeReply(
      statusCode: http.statusCode,
      contentType: (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased(),
      data: data
    )
  }

  /// 在场字节嗅探（响应已经下载完时的零成本判定）：Nuke 默认解码器按内容识别
  /// GIF 并把原始字节挂到 container.data；Nuke 14 默认处理器会清掉 data，
  /// 本仓在 TiebaMetadataPreservingProcessor 中恢复，所以经过显示档处理器的响应仍可判。
  public static func isGIFContainer(_ container: ImageContainer) -> Bool {
    if container.type == .gif { return true }
    if let data = container.data {
      return data.starts(with: [0x47, 0x49, 0x46, 0x38]) // "GIF8"
    }
    return false
  }


  /// 运行时调整缓存上限（对齐"设置 → 最大缓存大小"滑块）。
  ///
  /// 调用点：TiebaAppBootstrap.applyCacheLimits 与 TiebaMoreSettingsViewController
  /// 的缓存档位变更（两条路径口径一致：内存走 memoryLimitBytes(forDiskBytes:)）。
  ///
  /// 线程：nonisolated，ImageCache/DataCache 自身线程安全，任意线程可调。
  public static func setCacheLimits(diskBytes: Int, memoryBytes: Int) {
    if let dataCache = pipeline.configuration.dataCache as? DataCache {
      let limit = max(0, diskBytes)
      // [修复 R23-1] 只在**缩容**时手动 sweep。
      // 原来无条件调用 → 启动路径与设置页滑块回调都会发起一次全目录扫描（扩容时纯属白做：
      // 旧数据仍然有效，没有任何需要立刻清掉的东西）。扩容交给 DataCache 自己的周期性清扫。
      let didShrink = limit < dataCache.sizeLimit
      dataCache.sizeLimit = limit
      if didShrink {
        // [B6] sweep() 是磁盘遍历（整目录 stat + 删超限文件，几百毫秒级；Nuke 14 起为 async）：
        // 调用点是「设置 → 最大缓存大小」滑块回调与启动路径，都是主线程 → 不能在主线程跑。
        // 挪到后台 utility；DataCache 自身线程安全（Sendable），与其它线程的读写并发安全。
        Task.detached(priority: .utility) {
          await dataCache.sweep()
        }
      }
    }
    if let imageCache = pipeline.configuration.imageCache as? ImageCache {
      let limit = min(max(0, memoryBytes), TiebaPerformanceCenter.currentSnapshot().budget.staticImageBytes)
      // 去重：Nuke 的 `costLimit` setter 已内置同步 trim（`_trim()`），原先再显式
      // `trim(toCost:)` 会把同一轮清扫做两遍。这里只写上限。
      if Thread.isMainThread {
        // 主线程（设置页滑块回调 / 启动路径）不承担同步 trim；连续滑块合并成
        // 一条后台延迟任务，只应用最后一个目标值（避免每格触发一次全量 trim）。
        let shouldSchedule = pendingCacheLimit.withLock { state -> Bool in
          let alreadyScheduled = state?.scheduled ?? false
          state = PendingCacheLimit(bytes: limit, scheduled: true)
          return !alreadyScheduled
        }
        guard shouldSchedule else { return }
        cacheLimitQueue.asyncAfter(deadline: .now() + cacheLimitDebounce) {
          let latest = pendingCacheLimit.withLock { state -> Int? in
            let value = state?.bytes
            state = nil
            return value
          }
          guard let latest,
                let imageCache = pipeline.configuration.imageCache as? ImageCache,
                imageCache.costLimit != latest else { return }
          imageCache.costLimit = latest
        }
      } else {
        // 后台路径立即应用，并撤销尚未落地的主线程合并值；`cacheLimitQueue.sync`
        // 与延迟任务共用同一串行队列，保证旧滑块值与新值不会乱序互相覆盖。
        pendingCacheLimit.withLock { $0 = nil }
        cacheLimitQueue.sync {
          guard imageCache.costLimit != limit else { return }
          imageCache.costLimit = limit
        }
      }
    }
  }

  /// 只清**内存**层（系统内存告警专用）：已解码位图 + 处理器/选项缓存 + GIF 探测结论，
  /// **不动磁盘缓存**。
  ///
  /// [B6] 为什么不复用 clearCaches()：`caches: [.all]` 会把 DataCache（默认上限
  /// 400MB 的原始图字节）一起删掉——内存告警时磁盘里那份非但没占内存压力，删了
  /// 还让用户回到列表时全部重新下载（perf.txt 第 147–167 行）。内存告警只该释放
  /// 已解码位图（ImageCache）、可重建的处理器/选项缓存与探测字典这类真占内存的东西。
  ///
  /// 线程：nonisolated，ImageCache 与 TiebaMutex 自身线程安全，任意线程可调。
  public static func clearMemoryCache() {
    // 退避中的预取重试/全局首图预取会在清空后立刻重新拉图并回填内存，一并取消。
    stopSpeculativeLoads()
    pipeline.cache.removeAll(caches: [.memory])
    // 处理器/选项缓存：纯派生对象，清掉后下次按需重建（图像显示结果与缓存键不变）。
    processorCache.withLock { $0.removeAll(keepingCapacity: false) }
    optionsCache.withLock { $0.removeAll(keepingCapacity: false) }
    // GIF 探测结论：只清内存表（磁盘副本保留，冷启动还能读回）；代次 +1 作废
    // 在途探测/磁盘回填/排队中的去抖写回 —— 否则工作完成后会把旧结论回填，或 1.5s
    // 后把「已清空」写进磁盘，白丢已有结论。
    gifProbeEpoch.withLock { $0 &+= 1 }
    let inFlightProbeTasks = gifProbeInFlight.withLock { state -> [Task<Bool?, Never>] in
      let tasks = state.flights.values.map(\.task)
      state.flights.removeAll(keepingCapacity: false)
      return tasks
    }
    for task in inFlightProbeTasks { task.cancel() }
    gifProbeResults.withLock { $0.removeAll(keepingCapacity: false) }
    gifProbeBackoff.withLock { $0.removeAll(keepingCapacity: false) }
    gifProbePersistState.withLock { state in
      state.generation &+= 1
      state.dirty = false
    }
  }

  /// 只清 Nuke 的两层缓存（手动"清理缓存"/系统内存告警用）。
  ///
  /// ⚠️ 内存层是已解码位图，只删 Caches 目录清不到它，必须走这个调用释放
  /// （内存告警时不清会被 watchdog 强杀）。
  /// ⚠️ 内存告警路径**不要**用它（会连磁盘原图缓存一起清），改用 `clearMemoryCache()`。
  public static func clearCaches() {
    // 手动/自动清缓存：同时取消退避重试与全局首图预取，避免清完又被写回。
    stopSpeculativeLoads()
    pipeline.cache.removeAll(caches: [.all])
  }

  /// 删除旧 TiebaImageIO 的磁盘目录（迁移后无主，clearCaches 清不到它）。
  /// 幂等；只在启动清理/手动清缓存调用，内存告警路径不要调（纯磁盘 I/O）。
  public static func removeLegacyImageCacheDirectory() {
    guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      return
    }
    try? FileManager.default.removeItem(
      at: base.appendingPathComponent("TiebaImageIO", isDirectory: true)
    )
  }

  // MARK: 内部

  /// 构造注入了 Referer 的 DataLoader：DataCache 启用时 URL 缓存必须关掉
  /// （cache-layers.md），Referer 写进 session 级 httpAdditionalHeaders，
  /// 该 session 发出的每个图片请求都会带上（含预取/表情/预览等所有调用方）。
  static func makeHeaderInjectingDataLoader(
    additionalHeaders: [String: String] = [:]
  ) -> DataLoader {
    let configuration = DataLoader.defaultConfiguration
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    // 离线/无网时快速失败（请求级 15–30s 超时），不要等系统网络恢复挂到 120s。
    configuration.waitsForConnectivity = false
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 60
    // 同一 session 全 App 复用；HTTP/2 由系统按 ALPN 自动多路复用。
    configuration.httpShouldUsePipelining = true
    configuration.httpMaximumConnectionsPerHost = 6

    var headers = configuration.httpAdditionalHeaders ?? [:]
    headers["Referer"] = referer
    for (key, value) in additionalHeaders {
      headers[key] = value
    }
    configuration.httpAdditionalHeaders = headers

    let loader = DataLoader(configuration: configuration)
    loader.delegate = TiebaTransferCollector("image")
    return loader
  }

}


// 在 Nuke 真正发起网络读取时计费，内存和磁盘命中不占名额。
private struct BudgetedImageLoader: DataLoading {
  let loader: DataLoader
  let prefetch: Bool

  private final class Ticket: Nuke.Cancellable {
    let lease: TiebaWorkBudget.Lease?
    let task = TiebaMutex<(any Nuke.Cancellable)?>(nil)
    private let finished = TiebaMutex(false)
    init(_ lease: TiebaWorkBudget.Lease?) {
      self.lease = lease
      if lease == nil { TiebaWorkBudget.foreground(1) }
    }
    func finish() {
      guard finished.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
      if let lease { lease.release() } else { TiebaWorkBudget.foreground(-1) }
    }
    func cancel() {
      task.withLock { $0 }?.cancel()
      finish()
    }
    deinit { finish() }
  }

  private struct Rejected: Nuke.Cancellable { func cancel() {} }

  func loadData(with request: URLRequest,
                didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
                completion: @escaping @Sendable (Error?) -> Void) -> any Nuke.Cancellable {
    let lease = prefetch ? TiebaWorkBudget.acquire("image") : nil
    if prefetch && lease == nil {
      completion(URLError(.dataNotAllowed))
      return Rejected()
    }
    let ticket = Ticket(lease)
    let task = loader.loadData(with: request, didReceiveData: { data, response in
      if prefetch { TiebaPerformanceMetrics.shared.increment("work.image.bytes", by: Double(data.count)) }
      didReceiveData(data, response)
    }, completion: { [ticket] error in
      ticket.finish()
      completion(error)
    })
    ticket.task.withLock { $0 = task }
    return ticket
  }
}
