// Set 的小工具：跨页面共用的展开/收起切换。
extension Set {
  /// 切换成员并返回切换后的包含状态。
  @discardableResult
  mutating func toggle(_ element: Element) -> Bool {
    if remove(element) != nil { return false }
    insert(element)
    return true
  }
}
