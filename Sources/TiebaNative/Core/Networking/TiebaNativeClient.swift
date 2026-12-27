// 贴吧 v12 协议的表单 / proto 门面（签名、multipart、Cookie 头在这里构造）。
//
// 2026-09-13：URLSession 栈已并入 TiebaHttpClient（唯一 session + 唯一 host
// 白名单 + async data(for:) 取消传播）。本文件只保留协议相关部分：错误类型、
// 签名器、请求装配；postForm/postProto 是 TiebaHttpClient.sendData 的薄封装。
import Foundation
import CryptoKit

enum TiebaClientError: LocalizedError {
  case invalidUrl
  case invalidMultipart
  case httpStatus(Int)
  case cancelled
  case invalidResponse
  case disallowedHost

  var errorDescription: String? {
    switch self {
    case .invalidUrl:
      return "Invalid request URL"
    case .invalidMultipart:
      return "Failed to build multipart body"
    case .httpStatus(let status):
      return "HTTP \(status)"
    case .cancelled:
      return "Request cancelled"
    case .invalidResponse:
      return "Invalid response data"
    case .disallowedHost:
      return "Request host is not allowed"
    }
  }
}

enum TiebaSigner {
  static let secret = "tiebaclient!!!"
  static let boundary = "--------7da3d81520810*"

  private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

  /// MD5（协议要求，算法无法更换）：走 CryptoKit `Insecure.MD5` + 静态查表零分配转 hex，
  /// 省掉每次签名 16 次 Foundation `String(format:)` 的堆分配。
  static func md5Hex(_ input: String) -> String {
    let digest = Insecure.MD5.hash(data: Data(input.utf8))
    var out = [UInt8]()
    out.reserveCapacity(32)
    for byte in digest {
      out.append(hexDigits[Int(byte >> 4)])
      out.append(hexDigits[Int(byte & 0x0f)])
    }
    return String(decoding: out, as: UTF8.self)
  }

  static func signFields(_ fields: [[String]], secret: String = secret) -> String {
    let sorted = fields.sorted { $0[0] < $1[0] }
    let raw = sorted.map { "\($0[0])=\($0[1])" }.joined()
    return md5Hex(raw + secret).lowercased()
  }

  /// 参数签名：按 key 升序无分隔符拼接（key1=value1key2=value2…）后做 md5。
  /// 历史上这里曾误用 "&" 分隔（与服务端不符恒错，登录 110001 的根因；
  /// 已用参考实现对照验证）；原生实现曾漏修同一处，导致后台 BGTask
  /// （c/s/msg 通知轮询、c/c/forum/msign 自动签到）全部带错签名：
  /// 服务端 HTTP 200 + error_code 静默拒绝、无日志（2026-08-31 核实修复）。
  static func signParams(_ params: [String: String], secret: String = secret) -> String {
    let sorted = params.sorted { $0.key < $1.key }
    let raw = sorted.map { "\($0.key)=\($0.value)" }.joined()
    return md5Hex(raw + secret).lowercased()
  }

  static func buildMultipartBody(
    formFields: [[String]],
    protoData: Data,
    skipSign: Bool
  ) throws -> Data {
    let boundary = TiebaSigner.boundary
    let allFields: [[String]]
    if skipSign {
      allFields = formFields
    } else {
      let sign = TiebaSigner.signFields(formFields)
      allFields = formFields + [["sign", sign]]
    }

    var body = Data()
    body.reserveCapacity(protoData.count + allFields.count * 96 + 128)

    func append(_ string: String) {
      body.append(contentsOf: string.utf8)
    }

    for field in allFields {
      guard field.count == 2 else {
        throw TiebaClientError.invalidMultipart
      }
      append("--\(boundary)\r\n")
      append("Content-Disposition: form-data; name=\"\(field[0])\"\r\n\r\n")
      append(field[1])
      append("\r\n")
    }

    append("--\(boundary)\r\n")
    append("Content-Disposition: form-data; name=\"data\"; filename=\"file\"\r\n\r\n")
    body.append(protoData)
    append("\r\n--\(boundary)--\r\n")
    return body
  }
}

/// 表单 / proto 门面。无状态（请求装配都是局部变量），Sendable 如实声明。
final class TiebaNativeClient: Sendable {
  static let shared = TiebaNativeClient()

  private init() {}

  /// requestId：历史取消登记表的键；发送走 TiebaHttpClient.sendData（async
  /// data(for:)，Task 取消即取消请求），该参数保留只为不改动既有调用点。
  func postForm(
    urlString: String,
    fields: [String: String],
    includeCommon: Bool,
    includeSign: Bool,
    requestId _: String,
    timeout: Double,
    coalescingKey: String? = nil,
    retryRead: Bool = false
  ) async throws -> [String: Any] {
    return try await TiebaHttpClient.withReadBudget(seconds: retryRead ? 35 : .infinity) {
      var headers = [
        "User-Agent": "tieba/12.41.7.1",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "Accept": "application/json",
        "Charset": "UTF-8",
        "Content-Type": "application/x-www-form-urlencoded"
      ]
      if let coalescingKey, !coalescingKey.isEmpty {
        headers[TiebaHttpClient.coalescingKeyHeader] = coalescingKey
      }
      var body = fields
      if includeCommon {
        body = TiebaBackgroundSnapshot.shared.commonParams().merging(body) { _, new in new }
      }
      if includeSign {
        body["sign"] = TiebaSigner.signParams(body)
      }
      let encoded = TiebaRoutePath.formBody(body)
      guard let data = encoded.data(using: .utf8), let url = URL(string: urlString) else {
        throw TiebaClientError.invalidUrl
      }

      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.timeoutInterval = timeout
      request.httpBody = data
      apply(headers, to: &request)
      request.setValue(buildCookieHeader(), forHTTPHeaderField: "Cookie")

      let responseData: Data
      if retryRead {
        responseData = try await TiebaHttpClient.retryRead {
          try await TiebaHttpClient.shared.sendData(request)
        }
      } else {
        responseData = try await TiebaHttpClient.shared.sendData(request)
      }
      if retryRead { try TiebaHttpClient.checkReadBudget() }
      guard
        let object = try JSONSerialization.jsonObject(with: responseData) as? [String: Any]
      else {
        throw TiebaClientError.invalidResponse
      }
      return object
    }
  }

  /// 写接口专用 v12 proto 通道：与 TiebaForumAPI.protoPost 的请求头 / Cookie /
  /// stoken 表单字段一致，但**不重试、不合并**（点赞/投票/拉黑等写操作非幂等）。
  /// 读接口仍走 TiebaForumAPI.protoPost（带有限重试与 coalescingKey）。
  func postV12ProtoNoRetry(
    path: String,
    cmd: String,
    protoData: Data,
    coalescingKey: String? = nil,
    timeout: Double = 15
  ) async throws -> Data {
    guard let url = URL(string: "https://tiebac.baidu.com\(path)?cmd=\(cmd)") else {
      throw TiebaClientError.invalidUrl
    }
    let snapshot = TiebaBackgroundSnapshot.shared
    let cuid = TiebaForumAPI.cuidValue()
    var formFields: [[String]] = []
    if !snapshot.stoken.isEmpty {
      formFields.append(["stoken", snapshot.stoken])
    }
    var headers: [String: String] = [
      "User-Agent": "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/135.0.0.0 Mobile Safari/537.36 tieba/12.64.1.1",
      "Accept-Language": "zh-CN,zh;q=0.9",
      "x_bd_data_type": "protobuf",
      "Charset": "UTF-8",
      "client_user_token": snapshot.uid,
      "Cookie": "ka=open; CUID=\(cuid); TBBRAND=SM-G9910",
      "cuid": cuid,
      "cuid_galaxy2": cuid,
      "cuid_gid": "",
      "cuid_galaxy3": cuid,
      "c3_aid": cuid,
      "client_type": "2",
    ]
    if let coalescingKey, !coalescingKey.isEmpty {
      headers[TiebaHttpClient.coalescingKeyHeader] = coalescingKey
    }
    return try await postProto(
      urlString: url.absoluteString,
      headers: headers,
      formFields: formFields,
      protoData: protoData,
      skipSign: true,
      requestId: "native-write-\(UUID().uuidString)",
      timeout: timeout
    )
  }

  /// requestId：同 postForm（历史参数，无行为）。
  func postProto(
    urlString: String,
    headers: [String: String],
    formFields: [[String]],
    protoData: Data,
    skipSign: Bool,
    requestId _: String,
    timeout: Double
  ) async throws -> Data {
    guard let url = URL(string: urlString) else {
      throw TiebaClientError.invalidUrl
    }
    let body = try TiebaSigner.buildMultipartBody(
      formFields: formFields,
      protoData: protoData,
      skipSign: skipSign
    )
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.httpBody = body
    request.setValue("multipart/form-data; boundary=\(TiebaSigner.boundary)", forHTTPHeaderField: "Content-Type")
    // URLSession 在请求声明 Accept-Encoding 时透明解压 gzip 响应。
    // 调用方传入的头可能覆盖默认值（例如 "gzip, deflate"）。
    apply(headers, to: &request)
    return try await TiebaHttpClient.shared.sendData(request)
  }

  private func apply(_ headers: [String: String], to request: inout URLRequest) {
    for (key, value) in headers {
      request.setValue(value, forHTTPHeaderField: key)
    }
  }

  private func buildCookieHeader() -> String {
    let snapshot = TiebaBackgroundSnapshot.shared
    var parts: [String] = []
    if !snapshot.bduss.isEmpty {
      parts.append("BDUSS=\(snapshot.bduss)")
    }
    if !snapshot.stoken.isEmpty {
      parts.append("STOKEN=\(snapshot.stoken)")
    }
    return parts.joined(separator: "; ")
  }
}
