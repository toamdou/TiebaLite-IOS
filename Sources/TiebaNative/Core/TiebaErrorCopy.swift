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
    if let urlError = error as? URLError {
      if let mapped = urlErrorMessage(for: urlError.code) { return mapped }
    } else {
      let nsError = error as NSError
      if nsError.domain == NSURLErrorDomain,
         let mapped = urlErrorMessage(for: URLError.Code(rawValue: nsError.code)) {
        return mapped
      }
    }

    if error is CancellationError { return cancelledMessage }

    if let clientError = error as? TiebaClientError {
      switch clientError {
      case .cancelled:
        return cancelledMessage
      case .httpStatus(let status):
        if (500...599).contains(status) { return serverUnavailableMessage }
        return clientError.localizedDescription
      case .invalidUrl, .invalidMultipart, .invalidResponse, .disallowedHost:
        return clientError.localizedDescription
      }
    }

    if let forumError = error as? TiebaForumAPIError {
      switch forumError {
      case .api(let code, let message):
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "操作失败（\(code)）" : message
      case .http(let status):
        if (500...599).contains(status) { return serverUnavailableMessage }
        return forumError.localizedDescription
      case .invalidResponse, .invalidURL:
        return forumError.localizedDescription
      }
    }

    if let squareError = error as? TiebaSquareAPIError {
      if case .http(let status) = squareError, (500...599).contains(status) {
        return serverUnavailableMessage
      }
      return squareError.localizedDescription
    }

    if let viewModelError = error as? TiebaViewModelError {
      let trimmed = viewModelError.message.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return viewModelError.message }
      return viewModelError.localizedDescription
    }

    if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
      return localized
    }

    let description = error.localizedDescription
    if !description.isEmpty { return description }
    return fallbackMessage
  }

  static func isOffline(_ error: Error) -> Bool {
    if let urlError = error as? URLError {
      return offlineURLErrorCodes.contains(urlError.code)
    }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain {
      return offlineURLErrorCodes.contains(URLError.Code(rawValue: nsError.code))
    }
    return false
  }

  private static func urlErrorMessage(for code: URLError.Code) -> String? {
    if offlineURLErrorCodes.contains(code) { return offlineMessage }
    switch code {
    case .timedOut:
      return timeoutMessage
    case .cancelled:
      return cancelledMessage
    default:
      return nil
    }
  }
}
