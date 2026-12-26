// 手写 protobuf wire-format 编解码（本仓 Proto/Generated 缺对应 pb 时的兜底）。
//
// 背景：F-D/F-E/F-F/F-G 的四个 proto 端点（广场找吧 get_square_forums、设置黑名单
// set_blacklist、吧等级 getLevelInfo、uid→用户 getUserByTiebaUid）在 aiotieba 里有
// 明确的 .proto 定义，但本仓 267 个生成 pb 里没有它们的 wrapper 类型。为了不复制
// TiebaForumAPI.protoPost 的身份参数 / 只读重试 / 在途合并，这里做两件事：
//   ① TiebaRawProtoMessage：一个「已编码字节原样透传」的 SwiftProtobuf 消息
//      （traverse 走 visitUnknown，二进制编码器逐字节 append），让手工拼好的请求体
//      能直接塞进 protoPost 的泛型通道；
//   ② TiebaProtoWire/TiebaProtoReader：无生成代码时的最小 varint/length-delimited
//      读写器，供各 API 文件拼请求、读响应。
// 等 root 生成上述 .pb.swift 后，本文件与各 API 里的手写编解码可整体删除换成生成类型
// （见交付报告「跨域需求」）。
import Foundation
import SwiftProtobuf

enum TiebaProtoWireError: LocalizedError {
  case truncated
  case invalidWireType(Int)
  case invalidFieldNumber(Int)
  case invalidUTF8

  var errorDescription: String? {
    switch self {
    case .truncated: return "protobuf 数据被截断"
    case .invalidWireType(let wire): return "protobuf 非法 wire type: \(wire)"
    case .invalidFieldNumber(let field): return "protobuf 非法字段号: \(field)"
    case .invalidUTF8: return "protobuf 字符串不是合法 UTF-8"
    }
  }
}

/// 最小 protobuf 写入器。写入方法都不抛错（纯字节拼接），只有读取才可能失败——
/// 这样它能在 `TiebaForumAPI.protoPost` 的**非 throwing** makeRequest 闭包里使用。
enum TiebaProtoWire {
  static func varint(_ value: UInt64) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(10)
    var remaining = value
    while true {
      let chunk = UInt8(remaining & 0x7F)
      remaining >>= 7
      if remaining == 0 {
        bytes.append(chunk)
        return bytes
      }
      bytes.append(chunk | 0x80)
    }
  }

  static func tag(_ field: Int, wire: Int) -> [UInt8] {
    varint(UInt64((field << 3) | wire))
  }

  /// proto3 语义：0 值不写（与生成代码一致，服务端按默认值处理）。
  static func fieldVarint(_ field: Int, _ value: Int64) -> [UInt8] {
    guard value != 0 else { return [] }
    return tag(field, wire: 0) + varint(UInt64(bitPattern: value))
  }

  static func fieldVarint(_ field: Int, _ value: UInt64) -> [UInt8] {
    guard value != 0 else { return [] }
    return tag(field, wire: 0) + varint(value)
  }

  static func fieldBytes(_ field: Int, _ bytes: [UInt8]) -> [UInt8] {
    tag(field, wire: 2) + varint(UInt64(bytes.count)) + bytes
  }

  static func fieldMessage(_ field: Int, _ bytes: [UInt8]) -> [UInt8] {
    fieldBytes(field, bytes)
  }

  static func fieldString(_ field: Int, _ text: String) -> [UInt8] {
    guard !text.isEmpty else { return [] }
    return fieldBytes(field, Array(text.utf8))
  }

  /// 贴吧 app 通道的请求外壳：`ReqIdl { DataReq data = 1 }`，
  /// `DataReq { CommonReq common = 1; ...业务字段 }`（GetLevelInfo 的 common 在 2 号位）。
  static func requestEnvelope(common: [UInt8], body: [UInt8], commonField: Int = 1) -> [UInt8] {
    var dataReq: [UInt8] = []
    dataReq += body
    dataReq += fieldMessage(commonField, common)
    return fieldMessage(1, dataReq)
  }
}

/// 逐字段读取 protobuf 消息体（未知字段按 wire type 跳过）。
struct TiebaProtoReader {
  private let bytes: [UInt8]
  private var index = 0

  init(_ data: Data) {
    bytes = [UInt8](data)
  }

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  var isAtEnd: Bool { index >= bytes.count }

  /// 读到下一个字段头；消息结束返回 nil。
  mutating func nextField() throws -> (field: Int, wire: Int)? {
    guard index < bytes.count else { return nil }
    let header = try readVarint()
    let field = Int(header >> 3)
    let wire = Int(header & 0x07)
    guard field > 0 else { throw TiebaProtoWireError.invalidFieldNumber(field) }
    return (field, wire)
  }

  mutating func readVarint() throws -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    while index < bytes.count {
      let byte = bytes[index]
      index += 1
      result |= UInt64(byte & 0x7F) << shift
      if byte & 0x80 == 0 { return result }
      shift += 7
      guard shift < 64 else { throw TiebaProtoWireError.truncated }
    }
    throw TiebaProtoWireError.truncated
  }

  mutating func readInt32() throws -> Int32 {
    Int32(truncatingIfNeeded: try readVarint())
  }

  mutating func readUInt32() throws -> UInt32 {
    UInt32(truncatingIfNeeded: try readVarint())
  }

  mutating func readInt64() throws -> Int64 {
    Int64(bitPattern: try readVarint())
  }

  mutating func readUInt64() throws -> UInt64 {
    try readVarint()
  }

  mutating func readBytes() throws -> Data {
    let length = Int(try readVarint())
    guard length >= 0, index + length <= bytes.count else { throw TiebaProtoWireError.truncated }
    let slice = bytes[index..<(index + length)]
    index += length
    return Data(slice)
  }

  mutating func readString() throws -> String {
    let data = try readBytes()
    guard let text = String(data: data, encoding: .utf8) else { throw TiebaProtoWireError.invalidUTF8 }
    return text
  }

  mutating func skip(wire: Int) throws {
    switch wire {
    case 0:
      _ = try readVarint()
    case 1:
      guard index + 8 <= bytes.count else { throw TiebaProtoWireError.truncated }
      index += 8
    case 2:
      _ = try readBytes()
    case 5:
      guard index + 4 <= bytes.count else { throw TiebaProtoWireError.truncated }
      index += 4
    default:
      throw TiebaProtoWireError.invalidWireType(wire)
    }
  }
}

/// 已编码字节原样透传的 SwiftProtobuf 消息。
///
/// 用途：`TiebaForumAPI.protoPost` 的请求体必须是一个 `SwiftProtobuf.Message`，
/// 而手工拼好的 wrapper 字节没有生成类型。`traverse` 把整段字节当 unknown fields
/// 交给编码器，`serializedData()` 逐字节还原（已对照 SwiftProtobuf 的
/// BinaryEncodingVisitor.visitUnknown → encoder.appendUnknown(data:) 确认）。
struct TiebaRawProtoMessage: SwiftProtobuf.Message, SwiftProtobuf._MessageImplementationBase {
  static let protoMessageName: String = "TiebaRawProtoMessage"

  var payload: Data
  var unknownFields = SwiftProtobuf.UnknownStorage()

  init() {
    payload = Data()
  }

  init(payload: Data) {
    self.payload = payload
  }

  mutating func decodeMessage<D: SwiftProtobuf.Decoder>(decoder: inout D) throws {
    // 不解析任何字段：本类型只用于「编码」方向。
  }

  func traverse<V: SwiftProtobuf.Visitor>(visitor: inout V) throws {
    if !payload.isEmpty {
      try visitor.visitUnknown(bytes: payload)
    }
  }

  static func == (lhs: TiebaRawProtoMessage, rhs: TiebaRawProtoMessage) -> Bool {
    lhs.payload == rhs.payload
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(payload)
  }
}

/// 手工编码的 proto 请求通道：复用 TiebaForumAPI.protoPost 的 header / Cookie /
/// 只读重试 / 在途合并，只把 common request 的序列化提前到闭包外（闭包不能 throw）。
enum TiebaProtoChannel {
  /// - Parameter build: 入参是已序列化的 CommonReq 字节，返回**已带外壳**的完整请求体。
  static func post(
    path: String,
    cmd: String,
    coalescingKey: String? = nil,
    build: ([UInt8]) throws -> [UInt8]
  ) async throws -> Data {
    let commonBytes = [UInt8](try TiebaForumAPI.commonRequest().serializedData())
    let payload = try build(commonBytes)
    return try await TiebaForumAPI.protoPost(
      path: path,
      cmd: cmd,
      coalescingKey: coalescingKey
    ) { _ in
      TiebaRawProtoMessage(payload: Data(payload))
    }
  }

  /// 解析嵌套的 Error 消息（Error.proto：error_code=1, error_msg=2, user_msg=3），
  /// 非 0 抛 TiebaForumAPIError.api（与生成 pb 路径的错误语义一致）。
  static func throwIfError(_ bytes: Data) throws {
    var reader = TiebaProtoReader(bytes)
    var code: Int32 = 0
    var message = ""
    while let field = try reader.nextField() {
      switch field.field {
      case 1: code = try reader.readInt32()
      case 2: message = try reader.readString()
      case 3: _ = try reader.readString()
      default: try reader.skip(wire: field.wire)
      }
    }
    if code != 0 {
      throw TiebaForumAPIError.api(code: code, message: message)
    }
  }

  /// 读完整个响应体，遇到指定字段（默认 1）里的嵌套 Error 就按 api 错误上抛。
  /// 只用于「响应里除了 error 没有其它需要的数据」的写接口。
  static func throwIfError(inResponse data: Data, errorField: Int = 1) throws {
    var reader = TiebaProtoReader(data)
    while let field = try reader.nextField() {
      if field.field == errorField, field.wire == 2 {
        try throwIfError(try reader.readBytes())
      } else {
        try reader.skip(wire: field.wire)
      }
    }
  }

  /// 只扫描顶层错误信封（默认字段 1）与必需数据字段（默认字段 2）是否存在，
  /// 不完整解码/映射响应体。读接口的 SWR 回源校验共用这一份，避免各 API
  /// 各自维护一份相似的信封扫描循环而漂移。
  static func validateResponseEnvelope(
    _ data: Data,
    errorField: Int = 1,
    dataField: Int = 2
  ) throws {
    var reader = TiebaProtoReader(data)
    var hasData = false
    while let field = try reader.nextField() {
      switch (field.field, field.wire) {
      case (errorField, 2):
        try throwIfError(try reader.readBytes())
      case (dataField, 2):
        hasData = true
        try reader.skip(wire: field.wire)
      default:
        try reader.skip(wire: field.wire)
      }
    }
    guard hasData else { throw TiebaForumAPIError.invalidResponse }
  }
}
