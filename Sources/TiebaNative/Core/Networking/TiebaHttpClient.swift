// 统一 HTTP 通道（JSON / form / multipart / HTML / proto）
//
// 2026-09-13 合并：原 TiebaHttpClient 与 TiebaNativeClient 是两套 URLSession 栈
// （各自 ephemeral 配置、各自 continuation、各自 tasks+lock+cancel、各自一份
// host 白名单），注释自认"两处必须同步修改"。现在只有这一条通道。
//
// 2026-10 [性能]：
//   - 同 key 在途请求合并：URL + method + 内容或显式读键 + 规范请求头 + 网络策略。
//     每位订阅者独立计时，Cookie/Authorization 参与精确比较，不会把
//     不同账号的请求合并；任一调用方取消只减少 waiter，最后一个 waiter 才
//     取消底层 Task，其他调用方仍能拿到同一结果。
//   - API session 关闭自动 Cookie 处理（Cookie 由调用方显式构造），复用同一
//     URLSession 让 HTTP/2 自行多路复用；提供只读重试助手（总预算 + 抖动退避 +
//     取消传播，绝不重试写请求）。
//   - 单例 NWPathMonitor 只提供快照，不按请求创建；超时按网络类型调整。
import Foundation
#if DEBUG
import os
private let tiebaNetworkPerfLog = Logger(subsystem: "com.tiebalite.app", category: "network-perf")
private let tiebaNetworkSignposter = OSSignposter(subsystem: "com.tiebalite.app", category: "network-perf")
#endif

/// raw 通道的错误（multipart 构造 / host 门禁）。strict 入口的状态码错误是
/// TiebaClientError.httpStatus（见 TiebaNativeClient）。
enum TiebaHttpError: LocalizedError {
  case invalidUrl
  case disallowedHost
  case invalidFormPart(String)
  case unsupportedFileUri(String)

  var errorDescription: String? {
    switch self {
    case .invalidUrl:
      return "Invalid request URL"
    case .disallowedHost:
      return "Request host is not allowed"
    case .invalidFormPart(let detail):
      return "Invalid multipart form part: \(detail)"
    case .unsupportedFileUri(let uri):
      return "Unsupported multipart file URI: \(uri)"
    }
  }
}

/// 原始响应。Sendable：跨 await 边界传回，不含非 Sendable 的 HTTPURLResponse。
///
/// bodyData 是唯一存储形态，body 是兼容旧调用点的按需 UTF-8 视图：新增调用点
/// 可直接把 bodyData 交给 JSONSerialization，避免 Data -> String -> Data 往返。
/// headers 的 key 已小写化且不含 set-cookie：CFNetwork 把多条 Set-Cookie 折成
/// ", " 连接的单个值，混进字典后无法还原逐条；cookie 单独走 setCookies。
struct TiebaHttpRawResponse: Sendable {
  let status: Int
  let statusText: String
  let headers: [String: String]
  let setCookies: [String]
  let bodyData: Data

  var body: String {
    String(data: bodyData, encoding: .utf8) ?? String(decoding: bodyData, as: UTF8.self)
  }
}

/// multipart 零件。自由字典先解成这个 Sendable 值结构再进 async 发送链
/// （Swift 6 region 检查不接受非 Sendable 值跨并发边界）。
struct TiebaHttpFormPart: Sendable {
  let name: String
  let value: String?
  let fileUri: String?
  let fileName: String?
  let mimeType: String?
}

private struct TiebaHttpTransportResponse: Sendable {
  let data: Data
  let statusCode: Int
  let headers: [String: String]
  let setCookies: [String]
}

private struct TiebaRequestKey: Hashable, Sendable {
  let method: String
  let url: String
  struct Header: Hashable, Sendable {
    let name: String
    let value: Data
  }
  let headers: [Header]
  let readKey: Data?
  let body: Data?
  let cachePolicyRaw: Int
  let requestFlags: UInt8
}

private struct TiebaInFlightEntry: Sendable {
  let id: UUID
  let task: Task<TiebaHttpTransportResponse, Error>
  var waiters: Int
  /// 合并命中时给这条共享任务提权用（多个 waiter 取最高优先级）。
  let priorityBox: TiebaURLSessionTaskBox
}

/// URLSessionDataTask 的取消把手。Task 取消时只做一次 cancel，不跨 actor 传递
/// Foundation 任务对象；手工串行化由 NSLock 保证。
private final class TiebaURLSessionTaskBox: @unchecked Sendable {
  private let lock = NSLock()
  private var task: URLSessionDataTask?
  private var cancellationRequested = false
  /// 合并命中时多个 waiter 共享一条底层任务：优先级取所有 waiter 的最高档。
  /// 低优先级预热在途时被用户点开（高优先级）复用，就要把底层任务提权，
  /// 否则高优先级请求会跟在 utility 预热后面排队。
  private var desiredPriority: Float

  let transferID: String?
  init(desiredPriority: Float, transferID: String? = nil) {
    self.transferID = transferID
    self.desiredPriority = desiredPriority
  }

  func install(_ task: URLSessionDataTask) {
    lock.lock()
    self.task = task
    task.priority = desiredPriority
    let shouldCancel = cancellationRequested
    lock.unlock()
    if shouldCancel {
      task.cancel()
    }
  }

  /// 只升不降：已按最高优先级调度的任务不会被后来加入的低优先级 waiter 降级。
  func raisePriority(to priority: Float) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard priority > desiredPriority else { return false }
    desiredPriority = priority
    task?.priority = priority
    return true
  }

  func cancel() {
    lock.lock()
    cancellationRequested = true
    let task = self.task
    lock.unlock()
    task?.cancel()
  }
}

/// 等一个共享 Task 的值，同时让当前 waiter 的取消立即返回。共享 Task 本身
/// 不随单个 waiter 取消；它由 TiebaHttpClient 的 waiter 计数决定是否取消。
private final class TiebaTaskValueWaiter<Success: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Success, Error>?
  private var storedResult: Result<Success, Error>?

  func install(_ continuation: CheckedContinuation<Success, Error>) {
    lock.lock()
    if let result = storedResult {
      lock.unlock()
      continuation.resume(with: result)
      return
    }
    self.continuation = continuation
    lock.unlock()
  }

  func resume(with result: Result<Success, Error>) {
    lock.lock()
    if storedResult != nil {
      lock.unlock()
      return
    }
    storedResult = result
    let continuation = self.continuation
    self.continuation = nil
    lock.unlock()
    continuation?.resume(with: result)
  }
}

/// 重定向门禁：URLSession 默认会跟随 3xx，但只对初始 URL 做了 host 白名单校验。
/// 重定向目标同样必须命中白名单且为 http(s)，否则禁止跟随（避免显式 Cookie 头
/// 被开放重定向带到白名单外的主机）。类无状态，回调在 callbackQueue 上执行。
private final class TiebaRedirectPolicyDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
    collector.urlSession(session, task: task, didFinishCollecting: metrics)
  }
  private let collector = TiebaTransferCollector("api")

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @Sendable @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url,
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      TiebaHttpClient.isAllowedHost(url)
    else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
}

/// 跨线程单例：唯一可变容器全部由 TiebaMutex 串行化；URLSession 自身 thread-safe。
final class TiebaHttpClient: @unchecked Sendable {
  static let shared = TiebaHttpClient()

  private let session: URLSession
  private let inFlight = TiebaMutex<[TiebaRequestKey: TiebaInFlightEntry]>([:])

  private let prewarmed = TiebaMutex<Bool>(false)

  private init() {
    // ephemeral 且显式清空 cookie storage / 禁止自动 cookie：
    // Cookie 由调用方按协议显式构造（Cookie 头），两侧不互相依赖。
    // 同一个 session 服务所有请求，HTTP/2 由系统按 ALPN 自动多路复用。
    // 使用并发受控的 OperationQueue 处理回调，避免默认串行队列在并发响应到达时排队阻塞。
    let callbackQueue = OperationQueue()
    callbackQueue.name = "com.tiebalite.http.callback"
    callbackQueue.qualityOfService = .userInitiated
    callbackQueue.maxConcurrentOperationCount = 4

    let configuration = Self.makeSessionConfiguration()
    session = URLSession(
      configuration: configuration,
      delegate: TiebaRedirectPolicyDelegate(),
      delegateQueue: callbackQueue
    )
    session.sessionDescription = "TiebaNative API"
  }

  /// 冷启动 TCP + TLS 1.3 + HTTP/2 ALPN 预连接：首屏之后在后台对贴吧主 API 域名发一次
  /// 极轻量 HEAD 探针，把 DNS 解析与 TLS 握手提前消化，用户首次点进贴吧/帖子直接复用热连接。
  func prewarmConnections() {
    // 投机预热：后台/低电量/蜂窝/低数据模式不发起；闸门未过时不记 done，后续仍可预热。
    guard TiebaNuke.allowsOpportunisticNetworkWork else { return }
    let shouldRun = prewarmed.withLock { done -> Bool in
      guard !done else { return false }
      done = true
      return true
    }
    guard shouldRun else { return }
    let hosts = ["https://tiebac.baidu.com/", "https://c.tieba.baidu.com/"]
    for raw in hosts {
      guard let url = URL(string: raw) else { continue }
      var request = URLRequest(url: url)
      request.httpMethod = "HEAD"
      request.timeoutInterval = 4
      request.networkServiceType = .background
      let task = session.dataTask(with: request) { _, _, _ in }
      task.priority = URLSessionTask.lowPriority
      task.resume()
    }
  }

  private static func makeSessionConfiguration() -> URLSessionConfiguration {
    // 用 .default 而不是 .ephemeral：ephemeral 不落 TLS session ticket / DNS 缓存，
    // 冷启动后每个域名都要重新完整握手（perf.txt: 会话票据 / TLS 复用）。Cookie 与
    // URLCache 在这里已显式关闭（nil / never / reloadIgnoringLocalCacheData），
    // 行为与 ephemeral 一致，只多出系统级连接缓存。
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 30
    // 资源总超时 90s：覆盖 15–60s 的单请求超时（弱网自适应上限 90s）+ 有限重试，
    // 但不让异常请求无限挂住。
    configuration.timeoutIntervalForResource = 90
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.waitsForConnectivity = false
    // iOS 10 起普通 HTTP 会忽略 pipelining 开关；保留无副作用，HTTP/2 复用由
    // 系统按 TLS ALPN 与单连接多流自动完成，httpMaximumConnectionsPerHost 仅兜底 H1。
    configuration.httpShouldUsePipelining = true
    configuration.httpMaximumConnectionsPerHost = 8
    configuration.allowsExpensiveNetworkAccess = true
    configuration.allowsConstrainedNetworkAccess = true
    return configuration
  }

  /// raw 入口：发一次请求并原样回传响应（不过滤状态码）。formParts 非空即
  /// multipart（文件按 URI 读盘、boundary 在这里构造）；否则 body 按 UTF-8
  /// 字符串直传。二者互斥——调用方保证同一请求只有一种体。
  ///
  /// requestId 参数已无行为（旧的取消登记表键）：取消现在由 Task 取消传播。
  /// 保留参数是为了不改动本文件之外的既有调用点。
  func send(
    urlString: String,
    method: String,
    headers: [String: String],
    body: String?,
    formParts: [TiebaHttpFormPart],
    requestId _: String,
    timeoutMs: Double?
  ) async throws -> TiebaHttpRawResponse {
    guard let url = URL(string: urlString) else {
      throw TiebaHttpError.invalidUrl
    }
    guard tiebaIsValidUrl(urlString, validSchemes: ["http": true, "https": true]) else {
      throw TiebaHttpError.invalidUrl
    }
    guard Self.isAllowedHost(url) else {
      throw TiebaHttpError.disallowedHost
    }

    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = max(0.001, (timeoutMs ?? 15000) / 1000)
    for (key, value) in headers {
      request.setValue(value, forHTTPHeaderField: key)
    }
    if formParts.isEmpty == false {
      let (data, contentType) = try buildMultipartBody(formParts)
      request.httpBody = data
      request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    } else if let body {
      request.httpBody = Data(body.utf8)
    }

    let response = try await perform(request)
    return TiebaHttpRawResponse(
      status: response.statusCode,
      statusText: HTTPURLResponse.localizedString(forStatusCode: response.statusCode),
      headers: response.headers,
      setCookies: response.setCookies,
      bodyData: response.data
    )
  }

  /// 严格入口（TiebaNativeClient 的 form/proto 通道）：非 2xx 抛
  /// TiebaClientError.httpStatus；host 白名单在发送核心里统一执行。
  func sendData(_ request: URLRequest) async throws -> Data {
    guard let url = request.url,
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.user == nil, url.password == nil,
      Self.isAllowedHost(url)
    else {
      throw TiebaClientError.disallowedHost
    }
    let response = try await perform(request)
    guard (200..<300).contains(response.statusCode) else {
      throw TiebaClientError.httpStatus(response.statusCode)
    }
    return response.data
  }

  // MARK: - 发送核心

  private func perform(_ originalRequest: URLRequest) async throws -> TiebaHttpTransportResponse {
    var request = originalRequest
    // API 层用私有头传业务语义合并键（如 page|forumId|pn）；它是本进程内部约定，
    // 服务端不该看到，发送前剔除。
    let explicitCoalescingKey = request.value(forHTTPHeaderField: Self.coalescingKeyHeader)
    if explicitCoalescingKey != nil {
      request.setValue(nil, forHTTPHeaderField: Self.coalescingKeyHeader)
    }
    let started = Self.now
    let baseTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : 15
    let deadline = min(Self.readDeadline ?? .infinity, started + min(baseTimeout, 90))
    let remaining = deadline - started
    guard remaining > 0 else { throw URLError(.timedOut) }
    request.timeoutInterval = TiebaNetworkMonitor.shared.adjustedTimeout(base: baseTimeout, maximum: remaining)
    // 用户可见交互走 responsiveData；低优先级（utility/background 预热等）降档，
    // 让系统把带宽与调度让给正在等待的页面请求。真正任务优先级仍由下面的
    // URLSessionDataTask.priority 按当前 Swift Task 优先级设置。
    let currentPriority = Task.currentPriority
    if currentPriority >= .medium {
      request.networkServiceType = .responsiveData
    } else if currentPriority > .background {
      request.networkServiceType = .default
    } else {
      request.networkServiceType = .background
    }

    let sink = TiebaPerformanceMetrics.shared
    let foreground = currentPriority >= .medium && !TiebaWorkBudget.speculative
    if foreground { TiebaWorkBudget.foreground(1) }
    let waitID = TiebaLoadTrace.current.map { _ in UUID().uuidString }
    if let waitID { TiebaLoadTrace.current?.mark("networkWait", fields: ["wait": waitID]) }
    var outcome = "error"
    defer {
      if foreground { TiebaWorkBudget.foreground(-1) }
      if let waitID {
        TiebaLoadTrace.current?.mark("response", fields: ["wait": waitID, "outcome": outcome])
      }
      sink.record("network.api.wait", duration: Self.now - started, dimensions: [
        "outcome": outcome, "priority": currentPriority >= .medium ? "visible" : "low"
      ])
    }
    do {
      try Task.checkCancellation()
      let response: TiebaHttpTransportResponse
      if let key = Self.coalescingKey(
        for: request,
        explicitKey: explicitCoalescingKey
      ) {
        // 物理任务仅受会话资源上限约束，短预算订阅者不能缩短其他人的等待。
        request.timeoutInterval = 90
        response = try await coalescedPerform(request: request, key: key, deadline: deadline, waitID: waitID)
      } else if Self.readDeadline != nil {
        let single = request
        let task = Task { try await self.transport(single, session: self.session, waitID: waitID) }
        defer { task.cancel() }
        response = try await Self.awaitShared(task, deadline: deadline)
      } else {
        response = try await transport(request, session: session, waitID: waitID)
      }
      try Task.checkCancellation()
      try Self.checkReadBudget()
      outcome = "success"
      return response
    } catch let error as URLError where error.code == .timedOut {
      outcome = "timeout"
      throw error
    } catch let error as TiebaClientError {
      throw error
    } catch is CancellationError {
      outcome = "cancelled"
      throw TiebaClientError.cancelled
    } catch let error as NSError
      where error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
    {
      outcome = "cancelled"
      throw TiebaClientError.cancelled
    }
  }

  private func coalescedPerform(
    request: URLRequest,
    key: TiebaRequestKey,
    deadline: TimeInterval,
    waitID: String?
  ) async throws -> TiebaHttpTransportResponse {
    guard Self.now < deadline else { throw URLError(.timedOut) }
    // 合并命中时按调用方优先级给在途任务提权（只升不降）。
    let priority = Self.urlSessionTaskPriority(Task.currentPriority)
    let acquisition = inFlight.withLock { table -> (entry: TiebaInFlightEntry, isDedupeHit: Bool, promoted: Bool) in
      if var existing = table[key] {
        let promoted = existing.priorityBox.raisePriority(to: priority)
        existing.waiters += 1
        table[key] = existing
        return (existing, true, promoted)
      }
      let id = UUID()
      let priorityBox = TiebaURLSessionTaskBox(desiredPriority: priority, transferID: id.uuidString)
      let task = Task<TiebaHttpTransportResponse, Error> {
        defer {
          self.finishInFlight(key: key, id: id)
        }
        return try await self.transport(request, session: self.session, cancellationBox: priorityBox)
      }
      let entry = TiebaInFlightEntry(id: id, task: task, waiters: 1, priorityBox: priorityBox)
      table[key] = entry
      return (entry, false, false)
    }

    if let waitID {
      TiebaLoadTrace.current?.mark("subscription", fields: ["wait": waitID, "transfer": acquisition.entry.id.uuidString])
    }
    if acquisition.isDedupeHit {
      TiebaPerformanceMetrics.shared.increment("network.api.coalesced")
    }
    if acquisition.promoted { TiebaPerformanceMetrics.shared.increment("network.api.promoted") }

    defer {
      releaseWaiter(key: key, id: acquisition.entry.id)
    }
    return try await Self.awaitShared(acquisition.entry.task, deadline: deadline)
  }

  private func finishInFlight(key: TiebaRequestKey, id: UUID) {
    inFlight.withLock { table in
      if table[key]?.id == id {
        table.removeValue(forKey: key)
      }
    }
  }

  private func releaseWaiter(key: TiebaRequestKey, id: UUID) {
    var taskToCancel: Task<TiebaHttpTransportResponse, Error>?
    inFlight.withLock { table in
      guard var entry = table[key], entry.id == id else { return }
      entry.waiters -= 1
      if entry.waiters <= 0 {
        table.removeValue(forKey: key)
        taskToCancel = entry.task
      } else {
        table[key] = entry
      }
    }
    // 最后一个等待者离开才取消底层网络；有别的 waiter 时共享 Task 保留。
    taskToCancel?.cancel()
  }

  private static func awaitShared(
    _ task: Task<TiebaHttpTransportResponse, Error>, deadline: TimeInterval
  ) async throws -> TiebaHttpTransportResponse {
    let waiter = TiebaTaskValueWaiter<TiebaHttpTransportResponse>()
    let timer = Task {
      do {
        try await Task.sleep(nanoseconds: UInt64(max(0, deadline - Self.now) * 1_000_000_000))
        waiter.resume(with: .failure(URLError(.timedOut)))
      } catch { /* 等待已结束 */ }
    }
    defer { timer.cancel() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<TiebaHttpTransportResponse, Error>) in
        waiter.install(continuation)
        Task {
          do {
            let value = try await task.value
            guard Self.now < deadline else { throw URLError(.timedOut) }
            waiter.resume(with: .success(value))
          } catch {
            waiter.resume(with: .failure(error))
          }
        }
      }
    } onCancel: {
      waiter.resume(with: .failure(CancellationError()))
    }
  }

  /// API 层传业务语义合并键的私有头：值形如 page|forumName|pn|sort。
  /// 同 key 才合并，账号 Cookie 等请求头仍需逐字节相等。
  static let coalescingKeyHeader = "X-Tieba-Coalescing-Key"

  private static func coalescingKey(
    for request: URLRequest,
    explicitKey: String?
  ) -> TiebaRequestKey? {
    // body stream 无法在不消费流的前提下做稳定哈希；这类请求不参与合并。
    guard request.httpBodyStream == nil else { return nil }
    let method = request.httpMethod ?? "GET"
    // POST 仅在业务层明确提供幂等读键时共享，忽略协议内的动态时间戳。
    let readKey = explicitKey.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
    guard method == "GET" || method == "HEAD" || (method == "POST" && readKey != nil) else { return nil }
    let headers = (request.allHTTPHeaderFields ?? [:]).map {
      TiebaRequestKey.Header(name: $0.key.lowercased(), value: Data($0.value.utf8))
    }.sorted { lhs, rhs in
      lhs.name == rhs.name ? lhs.value.lexicographicallyPrecedes(rhs.value) : lhs.name < rhs.name
    }
    return TiebaRequestKey(
      method: method,
      url: request.url?.absoluteString ?? "",
      headers: headers,
      readKey: readKey,
      body: readKey == nil ? request.httpBody : nil,
      cachePolicyRaw: Int(request.cachePolicy.rawValue),
      requestFlags: requestFlags(request)
    )
  }

  private static func requestFlags(_ request: URLRequest) -> UInt8 {
    var flags: UInt8 = 0
    if request.allowsCellularAccess { flags |= 1 << 0 }
    if request.allowsExpensiveNetworkAccess { flags |= 1 << 1 }
    if request.allowsConstrainedNetworkAccess { flags |= 1 << 2 }
    if request.httpShouldHandleCookies { flags |= 1 << 3 }
    return flags
  }

  private func transport(
    _ request: URLRequest,
    session: URLSession,
    cancellationBox sharedBox: TiebaURLSessionTaskBox? = nil,
    waitID: String? = nil
  ) async throws -> TiebaHttpTransportResponse {
#if DEBUG
    let started = DispatchTime.now().uptimeNanoseconds
    let signpostID = tiebaNetworkSignposter.makeSignpostID()
    let interval = tiebaNetworkSignposter.beginInterval("TiebaHTTPRequest", id: signpostID)
    defer {
      tiebaNetworkSignposter.endInterval("TiebaHTTPRequest", interval)
    }
#endif

    // 合并路径复用 waiter 共享的 box（优先级由 coalescedPerform 管理并可在命中时
    // 提权）；非合并路径按当前 Swift Task 优先级新建。
    let cancellationBox = sharedBox ?? TiebaURLSessionTaskBox(
      desiredPriority: Self.urlSessionTaskPriority(Task.currentPriority)
    )
    let response = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<TiebaHttpTransportResponse, Error>) in
        let task = session.dataTask(with: request) { data, urlResponse, error in
          if let error {
            continuation.resume(throwing: error)
            return
          }
          guard let http = urlResponse as? HTTPURLResponse else {
            continuation.resume(throwing: TiebaClientError.invalidResponse)
            return
          }
          continuation.resume(returning: TiebaHttpTransportResponse(
            data: data ?? Data(),
            statusCode: http.statusCode,
            headers: Self.lowercasedHeaders(http),
            setCookies: Self.setCookieStrings(http, url: request.url)
          ))
        }
        task.taskDescription = sharedBox?.transferID ?? waitID ?? TiebaLoadTrace.current?.id
        cancellationBox.install(task)
        TiebaPerformanceMetrics.shared.increment("network.api.started")
        task.resume()
      }
    } onCancel: {
      cancellationBox.cancel()
    }

#if DEBUG
    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    if elapsedMs >= 1500 {
      let path = request.url?.path ?? ""
      tiebaNetworkPerfLog.debug(
        "slow http request path=\(path, privacy: .public) ms=\(elapsedMs, privacy: .public)"
      )
    }
#endif
    return response
  }

  private static func urlSessionTaskPriority(_ priority: TaskPriority) -> Float {
    if priority >= .high { return 0.75 }
    if priority >= .medium { return 0.5 }
    if priority > .background { return 0.25 }
    return 0.1
  }

  // MARK: - 只读重试助手

  /// 只读请求的有限重试策略：总预算内最多 `maxAttempts` 次（含首次），
  /// 指数退避 + ±25% 抖动，避免多页面同时重试叠成尖峰。
  struct ReadRetryPolicy: Sendable {
    var maxAttempts: Int
    var totalDeadline: TimeInterval
    var baseDelay: TimeInterval
    var maxDelay: TimeInterval

    static let `default` = ReadRetryPolicy(
      maxAttempts: 2,
      totalDeadline: 35,
      baseDelay: 0.25,
      maxDelay: 1.0
    )

    init(
      maxAttempts: Int = 2,
      totalDeadline: TimeInterval = 35,
      baseDelay: TimeInterval = 0.25,
      maxDelay: TimeInterval = 1.0
    ) {
      self.maxAttempts = max(1, maxAttempts)
      self.totalDeadline = max(0, totalDeadline)
      self.baseDelay = max(0, baseDelay)
      self.maxDelay = max(0, maxDelay)
    }
  }

  private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
  @TaskLocal private static var readDeadline: TimeInterval?

  static var remainingReadTime: TimeInterval? { readDeadline.map { max(0, $0 - now) } }

  static func checkReadBudget() throws {
    try Task.checkCancellation()
    if let readDeadline, now >= readDeadline { throw URLError(.timedOut) }
  }

  /// 自定义重试循环也可包在同一预算内。嵌套调用只能缩短截止时间。
  static func withReadBudget<T>(seconds: TimeInterval, operation: () async throws -> T) async throws -> T {
    guard seconds.isFinite else { return try await operation() }
    let deadline = min(readDeadline ?? .infinity, now + max(0, seconds))
    return try await $readDeadline.withValue(deadline) {
      try checkReadBudget()
      let value = try await operation()
      try checkReadBudget()
      return value
    }
  }

  /// 通用只读重试：仅重试 5xx 与传输/超时类错误，绝不重试取消、业务错误或写请求。
  /// 调用方保证 operation 是幂等读操作；写接口不要调用本方法。
  static func retryRead<T>(
    policy: ReadRetryPolicy = .default,
    operation: () async throws -> T
  ) async throws -> T {
    let deadline = min(readDeadline ?? .infinity, now + policy.totalDeadline)
    var attempt = 0
    while true {
      try Task.checkCancellation()
      guard now < deadline else { throw URLError(.timedOut) }
      attempt += 1
      do {
        return try await $readDeadline.withValue(deadline) {
          try checkReadBudget()
          let value = try await operation()
          try checkReadBudget()
          return value
        }
      } catch {
        if error is CancellationError { throw error }
        if let clientError = error as? TiebaClientError, case .cancelled = clientError {
          throw error
        }
        if Task.isCancelled { throw CancellationError() }
        guard attempt < policy.maxAttempts, isRetryableReadError(error) else { throw error }
        let remaining = deadline - now
        guard remaining > 0 else { throw error }
        let exponent = pow(2.0, Double(attempt - 1))
        let baseDelay = min(policy.baseDelay * exponent, max(policy.maxDelay, policy.baseDelay))
        let jittered = baseDelay * Double.random(in: 0.75...1.25)
        guard jittered < remaining else { throw error }
        // Task.sleep 被取消时抛 CancellationError，原样传播（不吞取消）。
        try await Task.sleep(nanoseconds: UInt64(max(jittered, 0) * 1_000_000_000))
      }
    }
  }

  /// 只读请求是否值得重试：服务端 5xx 与传输/超时类错误；离线类快速失败不重试。
  static func isRetryableReadError(_ error: Error) -> Bool {
    if error is CancellationError { return false }
    if let clientError = error as? TiebaClientError {
      switch clientError {
      case .httpStatus(let status):
        return (500...599).contains(status)
      case .cancelled, .invalidUrl, .invalidMultipart, .invalidResponse, .disallowedHost:
        return false
      }
    }
    if let forumError = error as? TiebaForumAPIError {
      switch forumError {
      case .http(let status):
        return (500...599).contains(status)
      case .api, .invalidResponse, .invalidURL:
        return false
      }
    }
    if let squareError = error as? TiebaSquareAPIError {
      if case .http(let status) = squareError { return (500...599).contains(status) }
      return false
    }
    if let urlError = error as? URLError {
      return isRetryableURLError(urlError.code)
    }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain {
      return isRetryableURLError(URLError.Code(rawValue: nsError.code))
    }
    return false
  }

  private static func isRetryableURLError(_ code: URLError.Code) -> Bool {
    switch code {
    case .timedOut, .cannotConnectToHost, .networkConnectionLost,
      .dnsLookupFailed, .cannotFindHost, .secureConnectionFailed:
      return true
    default:
      return false
    }
  }

  /// host 白名单（全仓唯一一份）：url 可能来自外部传入的请求描述，不设门禁
  /// 就能把带 Cookie 的请求改道第三方；白名单外一律 fail closed，仅放行
  /// *baidu.com（loopback 仅 DEBUG 放行，Release 不保留调试后门）。
  fileprivate static func isAllowedHost(_ url: URL) -> Bool {
    guard let host = url.host else { return false }
    let lower = host.lowercased()
    #if DEBUG
    if lower == "localhost" || lower == "127.0.0.1" || lower == "::1" {
      return true
    }
    #endif
    return lower == "baidu.com" || lower.hasSuffix(".baidu.com")
  }

  // MARK: - 响应头

  /// 全量头小写化；set-cookie 剔除（见 TiebaHttpRawResponse 注释）。
  private static func lowercasedHeaders(_ response: HTTPURLResponse) -> [String: String] {
    var out: [String: String] = [:]
    for (key, value) in response.allHeaderFields {
      guard let key = key as? String else { continue }
      let lower = key.lowercased()
      if lower == "set-cookie" { continue }
      out[lower] = String(describing: value)
    }
    return out
  }

  /// 逐条还原 Set-Cookie。CFNetwork 在 allHeaderFields 与
  /// value(forHTTPHeaderField:) 里都把多条折成 ", " 连接的单个值；按逗号硬切会
  /// 切碎 Expires 里的日期（"Expires=Wed, 21 Oct ..."）。Foundation 的 cookie
  /// 解析器本来就是干这个的，用它还原成逐条后拼回 name=value。
  private static func setCookieStrings(_ response: HTTPURLResponse, url: URL?) -> [String] {
    // value(forHTTPHeaderField:) 大小写不敏感；补一层 allHeaderFields 扫描是因为
    // 个别 CFNetwork 版本对重复头只在字典里保留值（字典键大小写随服务端）。
    var raw: String?
    if let direct = response.value(forHTTPHeaderField: "Set-Cookie") {
      raw = direct
    } else {
      for (key, value) in response.allHeaderFields where (key as? String)?.lowercased() == "set-cookie" {
        raw = String(describing: value)
      }
    }
    guard let raw else { return [] }
    guard let url else { return [raw] }
    let parsed = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": raw], for: url)
    if parsed.isEmpty { return [raw] }
    return parsed.map { "\($0.name)=\($0.value)" }
  }

  // MARK: - multipart

  /// 拼 multipart 体：formParts 的文件部件在这里读盘。
  /// 调用方在后台任务上调用，Data(contentsOf:) 不占主线程。
  private func buildMultipartBody(_ parts: [TiebaHttpFormPart]) throws -> (Data, String) {
    let boundary = "TiebaNative-\(UUID().uuidString)"
    let crlf = "\r\n"
    var body = Data()

    func append(_ string: String) {
      body.append(Data(string.utf8))
    }

    for part in parts {
      guard !part.name.isEmpty else {
        throw TiebaHttpError.invalidFormPart("missing name")
      }
      append("--\(boundary)\(crlf)")
      if let fileUri = part.fileUri, !fileUri.isEmpty {
        let fileName = Self.multipartFileName(part.fileName ?? "file")
        // 调用方显式给了就用（显式优先），否则按文件名扩展名查 TiebaMimeTypes 全表。
        // 不让系统 UTType 单独决定：服务端/分享进来的冷门扩展名（sdc / kpr / pcf.Z …）
        // 它查不到，而 multipart 的 Content-Type 一旦错，接收侧就按错误类型处理。
        let mimeType = part.mimeType ?? Self.mimeType(forFileName: fileName)
        // 安全审计 S7：name 同样过一遍头参数清洗（见 multipartHeaderParameter）。
        let name = Self.multipartHeaderParameter(part.name)
        append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\(crlf)")
        append("Content-Type: \(mimeType)\(crlf)\(crlf)")
        body.append(try readFileData(fileUri))
      } else {
        append("Content-Disposition: form-data; name=\"\(Self.multipartHeaderParameter(part.name))\"\(crlf)\(crlf)")
        append(part.value ?? "")
      }
      append(crlf)
    }
    append("--\(boundary)--\(crlf)")
    return (body, "multipart/form-data; boundary=\(boundary)")
  }

  /// 文件部件的 Content-Type：按扩展名查 TiebaMimeTypes（304 条全表，内部自带 UTType 兜底），
  /// 表里也没有才退回 application/octet-stream。扩展名统一小写后再查：服务端给的
  /// 文件名常是 IMG_0001.JPG 这种大写形态，而表是大小写敏感的。
  private static func mimeType(forFileName fileName: String) -> String {
    let fileExtension = URL(fileURLWithPath: fileName).pathExtension.lowercased()
    guard !fileExtension.isEmpty, let mime = TiebaMimeTypes.mimeType(forExtension: fileExtension) else {
      return "application/octet-stream"
    }
    return mime
  }

  /// 安全审计 S7：multipart 头里的 name/filename 不能原样插值。
  /// - `\r`/`\n`/NUL 会把一个参数拆成额外的头（头注入），一律剥掉；
  /// - `"` 会提前闭合 quoted-string（可在 filename 后伪造 `; name=...`），
  ///   按 RFC 2616 quoted-string 规则转义成 `\"`；反斜杠本身也要先转义，
  ///   否则输入里的 `\"` 会变成合法转义而漏掉真正的引号。
  /// 空串原样返回（name 缺失由调用方前面的 isEmpty 校验拦住）。
  private static func multipartHeaderParameter(_ raw: String) -> String {
    let stripped = raw
      .replacingOccurrences(of: "\r", with: "")
      .replacingOccurrences(of: "\n", with: "")
      .replacingOccurrences(of: "\u{0}", with: "")
    return stripped
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
  }

  /// 文件名只保留 basename 再过头参数清洗：filename 是服务端可能直接当路径用的
  /// 字段，不接受调用方（分享 URI/系统名）带进来的 `../` 目录成分。
  private static func multipartFileName(_ raw: String) -> String {
    let base = URL(fileURLWithPath: raw.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
    let cleaned = multipartHeaderParameter(base)
    return cleaned.isEmpty ? "file" : cleaned
  }

  /// 只支持本地文件（file:// 或绝对路径）——当前 multipart 调用点是头像上传。
  /// http(s) 的文件部件不做静默支持：抛错比悄悄多一次网络请求更好定位。
  private func readFileData(_ uriString: String) throws -> Data {
    if uriString.hasPrefix("http://") || uriString.hasPrefix("https://") {
      throw TiebaHttpError.unsupportedFileUri(uriString)
    }
    let url: URL
    if uriString.hasPrefix("file://") {
      if let parsed = URL(string: uriString) {
        url = parsed
      } else {
        // 路径含空格/中文时 URL(string:) 可能返回 nil（RFC 3986 不认裸空格）：
        // 去掉 scheme 后按文件路径构造（URL(fileURLWithPath:) 会做百分号编码）。
        url = URL(fileURLWithPath: String(uriString.dropFirst("file://".count)))
      }
    } else if uriString.hasPrefix("/") {
      url = URL(fileURLWithPath: uriString)
    } else {
      throw TiebaHttpError.unsupportedFileUri(uriString)
    }
    // 安全审计 S7：文件部件只允许读 App 沙盒内 tmp / Caches / Documents 里的
    // 真实文件。正常调用方（头像上传副本落在 Caches）不受影响；而 file:///etc/passwd、
    // `../../` 抽到沙盒外的路径会被挡住——否则 multipart 等于一个任意本地文件读取器。
    // 先 standardize 消掉 `..`，再解析符号链接（链接本身在缓存目录、目标在沙盒外
    // 的情况要按真实路径判）。不存在的路径也会走到下面 Data(contentsOf:) 报错。
    let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
    guard Self.isAllowedUploadRoot(resolved) else {
      throw TiebaHttpError.unsupportedFileUri(uriString)
    }
    do {
      return try Data(contentsOf: resolved)
    } catch {
      throw TiebaHttpError.invalidFormPart(
        "cannot read file \(resolved.lastPathComponent): \(error.localizedDescription)"
      )
    }
  }

  /// 上传文件部件的允许根目录（标准文件 URL 前缀比较）。
  /// 用「根 + "/"」比较而不是裸 hasPrefix：否则 `/tmp/abc` 会被 `/tmp/a` 误命中。
  private static func isAllowedUploadRoot(_ url: URL) -> Bool {
    let candidate = url.standardizedFileURL.resolvingSymlinksInPath().path
    let roots = [
      FileManager.default.temporaryDirectory,
      TiebaFileSystem.cacheDirectory,
      FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
    ]
    return roots.contains { root in
      let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
      let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
      return candidate == rootPath || candidate.hasPrefix(prefix)
    }
  }
}


final class TiebaTransferCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let channel: String
  private let sessionID = UUID().uuidString
  init(_ channel: String) { self.channel = channel }

  func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
    TiebaPerformanceMetrics.shared.increment("network.\(channel).started")
    // 不采集外部库设置的 taskDescription。
    task.taskDescription = TiebaLoadTrace.current?.id
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
    func interval(_ start: Date?, _ end: Date?) -> TimeInterval? {
      guard let start, let end, end >= start else { return nil }
      return end.timeIntervalSince(start)
    }
    let sink = TiebaPerformanceMetrics.shared
    sink.increment("network.\(channel).collected")
    let transfers = metrics.transactionMetrics.filter { $0.resourceFetchType == .networkLoad }
    guard !transfers.isEmpty else { return }
    let taskID = sessionID + "-" + String(task.taskIdentifier)
    let parent = task.taskDescription ?? ""
    sink.record("network.\(channel).task", duration: metrics.taskInterval.duration, dimensions: [
      "task": taskID, "parent": parent,
      "redirects": String(metrics.redirectCount), "transactions": String(transfers.count)
    ])
    for (index, transfer) in transfers.enumerated() {
      let proto = transfer.networkProtocolName ?? "unknown"
      var fields = [
        "task": taskID, "parent": parent, "index": String(index),
        "protocol": ["http/1.1", "h2", "h3"].contains(proto) ? proto : "other",
        "reused": String(transfer.isReusedConnection)
      ]
      // 各时间点均相对物理任务起点，单位为秒。TTFB 包含上传。
      for (name, date) in [("requestStart", transfer.requestStartDate),
                           ("responseStart", transfer.responseStartDate),
                           ("responseEnd", transfer.responseEndDate)] {
        if let offset = interval(metrics.taskInterval.start, date) { fields[name] = String(offset) }
      }
      for (name, count) in [("requestHeaderBytes", transfer.countOfRequestHeaderBytesSent),
                            ("requestBodyBytes", transfer.countOfRequestBodyBytesSent),
                            ("responseHeaderBytes", transfer.countOfResponseHeaderBytesReceived),
                            ("responseBodyBytes", transfer.countOfResponseBodyBytesReceived)] where count >= 0 {
        fields[name] = String(count)
      }
      sink.record("network.\(channel).transaction", duration: interval(transfer.fetchStartDate, transfer.responseEndDate), dimensions: fields)
      let bytes = transfer.countOfResponseBodyBytesReceived
      if bytes >= 0 { sink.increment("network.\(channel).bodyBytes", by: Double(bytes)) }
      sink.recordNetworkTransfer(
        dns: interval(transfer.domainLookupStartDate, transfer.domainLookupEndDate),
        connection: interval(transfer.connectStartDate, transfer.connectEndDate),
        tls: interval(transfer.secureConnectionStartDate, transfer.secureConnectionEndDate),
        ttfb: interval(transfer.requestStartDate, transfer.responseStartDate),
        download: interval(transfer.responseStartDate, transfer.responseEndDate),
        elapsed: interval(transfer.fetchStartDate, transfer.responseEndDate)
      )
    }
  }

}
