import Foundation

enum TiebaProtoError: LocalizedError {
  case invalidDescriptor
  case messageNotFound(String)
  case invalidPayload(String)
  case invalidWire(String)

  var errorDescription: String? {
    switch self {
    case .invalidDescriptor:
      return "Invalid protobuf descriptor JSON"
    case .messageNotFound(let path):
      return "Protobuf message not found: \(path)"
    case .invalidPayload(let reason):
      return "Invalid protobuf payload: \(reason)"
    case .invalidWire(let reason):
      return "Invalid protobuf wire data: \(reason)"
    }
  }
}

struct TiebaProtoField {
  let name: String
  let id: Int
  let type: String
  let repeated: Bool
  let protoName: String

  /// proto3 JSON 键（ToJsonName，与 SwiftProtobuf 输出对齐）：
  /// "_abstract" → "Abstract"、"thread_info" → "threadInfo"，普通驼峰名恒等。
  /// 解码反查表按此构建——前导下划线/snake_case 字段的 JSON 键既不等于
  /// 描述符里的 name 也不等于 protoName，不建表会归一化透传导致按 canonical
  /// 名取值的消费方落空（信息流摘要空白的根因；_clientType 同族）。
  static func toJsonName(_ input: String) -> String {
    var result = ""
    var capitalizeNext = false
    for char in input {
      if char == "_" {
        capitalizeNext = true
        continue
      }
      if capitalizeNext {
        result.append(Character(String(char).uppercased()))
        capitalizeNext = false
      } else {
        result.append(char)
      }
    }
    return result
  }
}

struct TiebaProtoMessage {
  let path: String
  let fields: [Int: TiebaProtoField]
  /// name → field 索引。walk() 一次性构建（initialize 时），
  /// 投影器 project() 按名查字段直接用，不再每消息重建。
  let fieldByName: [String: TiebaProtoField]
  /// protoName → field 索引（仅当 protoName 非空且 ≠ name）。
  /// SwiftProtobuf 的 JSON 键可能用 proto 原名（如 "_client_type"），
  /// 解码时按此反查回 canonical name。
  let fieldByProtoName: [String: TiebaProtoField]
  /// proto3-JSON 键（ToJsonName）→ field 索引。前导下划线字段（"_abstract"
  /// → "Abstract"）与 snake_case protoName（"thread_info" → "threadInfo"）
  /// 的 JSON 键两头都不沾，必须经此表反查（信息流摘要空白根因修复，
  /// 2026-08-30）。
  let fieldByJSONName: [String: TiebaProtoField]
  /// 解码热路径的合并反查表：把 name / protoName / JSON 键三张表按旧优先级
  /// （name > protoName > JSON 键）预合并成一次查表。归一化对响应里**每个**
  /// 字段键都要反查一次，旧实现是最多三次哈希查找 + 两次可选链；合并后一次命中。
  let fieldByAnyName: [String: TiebaProtoField]
}

/// proto-descriptors.json 描述符注册表（2026-08-29 角色变化）：
/// wire 解码/编码已由 SwiftProtobuf 生成代码接管（原 TiebaSwiftProtoCodec 编解码层
/// 已随 Core/Proto/TiebaSwiftProtoCodec.swift 在 2026-12 死代码清理中删除），
/// 本注册表仅保留描述符模型，供解码输出的 int64 归一化按 schema
/// 还原数字形状，映射层无需感知 int64 的字符串/数字差异。
/// （enum 归一化层已删除：描述符无任何 enum 节点、生成代码无 SwiftProtobuf.Enum，
/// SwiftProtobuf JSON 对真实 schema 永远不会输出枚举值名——该分支不可达。）
/// 并发契约：描述符表在 `shared` 的静态初始化里**一次性建完**，之后只读；
/// resolveCache 由 NSLock 保护。Swift 6 下以 @unchecked Sendable 声明该不变量。
final class TiebaProtoRegistry: @unchecked Sendable {
  /// 首次访问时一次性构建（static let 的线程安全初始化语义）。
  ///
  /// 旧实现是 `static let shared = TiebaProtoRegistry()` + 启动期后台
  /// `loadBundled()` 往 `messages` 里写：首屏请求的解码与后台构建并发时，
  /// 读方可能看到半张表（strict concurrency 下是无锁数据竞争）。现在"发布即
  /// 完整"：谁先访问 `shared` 谁触发构建，所有读方看到的必是建完的整张表。
  static let shared: TiebaProtoRegistry = {
    let registry = TiebaProtoRegistry()
    registry.loadBundledDescriptors()
    return registry
  }()

  private var messages: [String: TiebaProtoMessage] = [:]
  private var resolveCache: [String: ResolveResult] = [:]
  private let resolveLock = NSLock()

  private enum ResolveResult {
    case message(TiebaProtoMessage)
    case notFound
  }

  private init() {}

  /// 建表。仅构建期（`shared` 静态初始化内）调用；运行期重置会与并发解码的
  /// 只读契约冲突，因此不再暴露为可随时调用的公开入口。
  private func initialize(json: String) throws {
    guard
      let data = json.data(using: .utf8),
      let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      throw TiebaProtoError.invalidDescriptor
    }
    messages = [:]
    resolveCache = [:]
    walk(object, path: "")
  }

  /// 兼容旧启动调用（TiebaAppBootstrap.runDeferredWork）：描述符已在 `shared`
  /// 初始化时构建完毕，这里只触发一次静态初始化；重复调用无副作用且线程安全。
  func loadBundled() {
    _ = TiebaProtoRegistry.shared
  }

  /// 描述符随 app bundle 发布（单一真源，不依赖运行时注入）。读不到就是构建坏了，
  /// 大声失败——不能让映射层在空注册表上静默产出错误数据。
  /// 只在 `shared` 的 static let 初始化里调用一次（此时尚未发布，单线程）。
  private func loadBundledDescriptors() {
    guard
      let url = Bundle.main.url(forResource: "proto-descriptors", withExtension: "json"),
      let json = try? String(contentsOf: url, encoding: .utf8),
      (try? initialize(json: json)) != nil
    else {
      preconditionFailure("proto-descriptors.json 缺失或无法解析")
    }
  }

  /// 递归遍历描述符 JSON，逐 message 预建字段索引表（仅构建期调用）。
  private func walk(_ object: [String: Any], path: String) {
    guard let nested = object["nested"] as? [String: Any] else { return }
    for (key, value) in nested {
      let fullPath = path.isEmpty ? key : "\(path).\(key)"
      guard let child = value as? [String: Any] else { continue }
      if let rawFields = child["fields"] as? [String: Any] {
        var fields: [Int: TiebaProtoField] = [:]
        for (fieldName, raw) in rawFields {
          guard
            let field = raw as? [String: Any],
            let id = field["id"] as? NSNumber
          else {
            continue
          }
          fields[id.intValue] = TiebaProtoField(
            name: fieldName,
            id: id.intValue,
            type: field["type"] as? String ?? "string",
            repeated: (field["rule"] as? String) == "repeated",
            protoName: field["protoName"] as? String ?? fieldName
          )
        }
        var fieldsByName: [String: TiebaProtoField] = [:]
        var fieldsByProtoName: [String: TiebaProtoField] = [:]
        var fieldsByJSONName: [String: TiebaProtoField] = [:]
        for field in fields.values {
          fieldsByName[field.name] = field
          if !field.protoName.isEmpty && field.protoName != field.name {
            fieldsByProtoName[field.protoName] = field
          }
          let jsonName = TiebaProtoField.toJsonName(field.protoName)
          if !jsonName.isEmpty && jsonName != field.name && jsonName != field.protoName {
            fieldsByJSONName[jsonName] = field
          }
        }
        // 三张反查表按旧优先级（name > protoName > JSON 键）预合并成一张，
        // 解码归一化每个字段只需一次哈希查找。合并顺序即优先级：先写入的
        // 键不被后写入覆盖，所以 name 永远优先，其次 protoName，最后 JSON 键。
        var fieldsByAnyName = fieldsByName
        for (name, field) in fieldsByProtoName where fieldsByAnyName[name] == nil {
          fieldsByAnyName[name] = field
        }
        for (name, field) in fieldsByJSONName where fieldsByAnyName[name] == nil {
          fieldsByAnyName[name] = field
        }
        messages[fullPath] = TiebaProtoMessage(
          path: fullPath, fields: fields,
          fieldByName: fieldsByName, fieldByProtoName: fieldsByProtoName,
          fieldByJSONName: fieldsByJSONName, fieldByAnyName: fieldsByAnyName
        )
      }
      walk(child, path: fullPath)
    }
  }

  func message(path: String) throws -> TiebaProtoMessage {
    guard let message = messages[path] else {
      throw TiebaProtoError.messageNotFound(path)
    }
    return message
  }

  /// 非抛出查表（解码归一化的热路径）：每个响应消息都要按 path 直查一次，
  /// 命中是常态、miss 只出现在 schema 漂移时——把常态路径的 throw 开销省掉。
  @inline(__always) func messageIfPresent(path: String) -> TiebaProtoMessage? {
    messages[path]
  }

  func resolveMessage(typeName: String, currentPath: String) throws -> TiebaProtoMessage {
    let trimmed = typeName.hasPrefix(".") ? String(typeName.dropFirst()) : typeName
    // 绝对类型名（自带命名空间）直接 O(1) 查表：既不需要相对名回退扫描，
    // 也不需要走 resolveCache 的锁。归一化里嵌套 message 字段是最热的解码路径，
    // 旧实现每个嵌套字段都要加解锁一次只为命中一条缓存——现在直接命中字典。
    if trimmed.contains(".") {
      return try message(path: trimmed)
    }
    let key = "\(currentPath)|\(trimmed)"

    resolveLock.lock()
    let cached = resolveCache[key]
    resolveLock.unlock()
    if let cached {
      switch cached {
      case .message(let message):
        return message
      case .notFound:
        throw TiebaProtoError.messageNotFound(trimmed)
      }
    }

    do {
      let resolved = try resolveRelative(typeName: trimmed, currentPath: currentPath)
      cache(key, .message(resolved))
      return resolved
    } catch {
      // Negative results are cached too: string/bytes fields probe resolveMessage
      // on every length-delimited read, and repeating the namespace fallback scan
      // on every miss is the hottest decode path.
      cache(key, .notFound)
      throw error
    }
  }

  private func cache(_ key: String, _ result: ResolveResult) {
    resolveLock.lock()
    resolveCache[key] = result
    resolveLock.unlock()
  }

  private func resolveRelative(typeName: String, currentPath: String) throws -> TiebaProtoMessage {
    var namespace = currentPath
    while true {
      let candidate = namespace.isEmpty ? typeName : "\(namespace).\(typeName)"
      if let message = messages[candidate] {
        return message
      }
      guard let dot = namespace.lastIndex(of: ".") else { break }
      namespace = String(namespace[..<dot])
    }
    if let message = messages[typeName] {
      return message
    }
    throw TiebaProtoError.messageNotFound(typeName)
  }
}
