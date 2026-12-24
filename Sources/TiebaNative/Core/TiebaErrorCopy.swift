// 统一错误文案（Foundation-only）：把网络/协议/业务错误映射成面向用户的中文提示。
//
// 规则：
// - 离线 / 无网络 → 当前网络不可用，请检查网络连接
// - 超时 → 网络较慢，请重试
// - HTTP 5xx → 服务暂时不可用
// - 取消 → 请求已取消
// - 其余优先保留服务端/业务 message，其次 LocalizedError/localizedDescription。
import Foundation

enum TiebaErrorCopy {
  private static let offlineMessage = "当前网络不可用，请检查网络连接"
  private static let timeoutMessage = "网络较慢，请重试"
  private static let serverUnavailableMessage = "服务暂时不可用"
  private static let cancelledMessage = "请求已取消"
  private static let fallbackMessage = "请求失败，请重试"

  private static let offlineURLErrorCodes: Set<URLError.Code> = [
    .notConnectedToInternet,
    .networkConnectionLost,
    .dataNotAllowed,
    .internationalRoamingOff,
    .callIsActive,
    .cannotConnectToHost,
    .cannotFindHost,
    .dnsLookupFailed,
  ]

  static func message(for error: Error) -> String {
    // 底层 URLError（含被 Nuke/URLSession 等包装过的 underlying error）先归一成中文网络文案。
    if let code = underlyingURLErrorCode(in: error), let mapped = urlErrorMessage(for: code) {
      return mapped
    }

    if error is CancellationError { return cancelledMessage }

    if let clientError = error as? TiebaClientError {
      switch clientError {
      case .cancelled:
        return cancelledMessage
      case .httpStatus(let status):
        return httpStatusMessage(status)
      case .invalidUrl:
        return "请求地址无效"
      case .invalidMultipart:
        return "请求内容无效，请重试"
      case .invalidResponse:
        return "服务返回数据异常，请稍后重试"
      case .disallowedHost:
        return "请求地址不受支持"
      }
    }

    if let httpError = error as? TiebaHttpError {
      switch httpError {
      case .invalidUrl:
        return "请求地址无效"
      case .disallowedHost:
        return "请求地址不受支持"
      case .invalidFormPart:
        return "请求内容无效，请重试"
      case .unsupportedFileUri:
        return "无法读取所选文件，请重新选择"
      }
    }

    if let forumError = error as? TiebaForumAPIError {
      switch forumError {
      case .api(let code, let message):
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "操作失败（\(code)）" : message
      case .http(let status):
        return httpStatusMessage(status)
      case .invalidResponse, .invalidURL:
        return forumError.localizedDescription
      }
    }

    if let squareError = error as? TiebaSquareAPIError {
      if case .http(let status) = squareError {
        if (500...599).contains(status) { return serverUnavailableMessage }
        return httpStatusMessage(status)
      }
      return squareError.localizedDescription
    }

    if let viewModelError = error as? TiebaViewModelError {
      let trimmed = viewModelError.message.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? fallbackMessage : viewModelError.message
    }

    if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
      return localized
    }

    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain,
       let mapped = urlErrorMessage(for: URLError.Code(rawValue: nsError.code)) {
      return mapped
    }
    let description = error.localizedDescription
    if !description.isEmpty { return description }
    return fallbackMessage
  }

  static func isOffline(_ error: Error) -> Bool {
    guard let code = underlyingURLErrorCode(in: error) else { return false }
    return offlineURLErrorCodes.contains(code)
  }

  /// 取消不是失败：调用方展示错误/弹 toast 前先判它，避免把切页/刷新取消冒成红字。
  static func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if let clientError = error as? TiebaClientError, case .cancelled = clientError {
      return true
    }
    return underlyingURLErrorCode(in: error) == .cancelled
  }

  /// 沿 NSError 的 underlyingError 链找第一个 NSURLErrorDomain 错误。
  private static func underlyingURLErrorCode(in error: Error, depth: Int = 0) -> URLError.Code? {
    if let urlError = error as? URLError { return urlError.code }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain {
      return URLError.Code(rawValue: nsError.code)
    }
    guard depth < 8,
      let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error
    else { return nil }
    return underlyingURLErrorCode(in: underlying, depth: depth + 1)
  }

  private static func httpStatusMessage(_ status: Int) -> String {
    switch status {
    case 400: return "请求参数有误"
    case 401: return "登录已失效，请重新登录"
    case 403: return "没有权限访问该内容"
    case 404: return "内容不存在或已删除"
    case 408: return "请求超时，请重试"
    case 429: return "请求过于频繁，请稍后重试"
    case 500...599: return serverUnavailableMessage
    default: return "请求失败（HTTP \(status)）"
    }
  }

  private static func urlErrorMessage(for code: URLError.Code) -> String? {
    if offlineURLErrorCodes.contains(code) { return offlineMessage }
    switch code {
    case .timedOut:
      return timeoutMessage
    case .cancelled:
      return cancelledMessage
    case .badServerResponse, .cannotLoadFromNetwork:
      return serverUnavailableMessage
    case .secureConnectionFailed, .serverCertificateUntrusted,
      .serverCertificateHasBadDate, .serverCertificateNotYetValid,
      .serverCertificateHasUnknownRoot:
      return "安全连接失败，请稍后重试"
    case .resourceUnavailable:
      return "网络资源暂时不可用，请稍后重试"
    case .cannotDecodeRawData, .cannotDecodeContentData, .cannotParseResponse:
      return "服务返回数据异常，请稍后重试"
    default:
      return nil
    }
  }
}
