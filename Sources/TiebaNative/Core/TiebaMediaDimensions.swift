import Foundation

/// 元数据必须来自同一组宽高，缺失时由展示层决定占位，不猜测原图尺寸。
nonisolated enum TiebaMediaDimensions {
  /// 只用策略已选中的资源做初排，不能为了通边主动提升清晰度。
  static func covers(width: Double, points: Double, scale: Double, url: String) -> Bool {
    guard width.isFinite, points.isFinite, scale.isFinite, points > 0, scale >= 1,
      width >= points * scale, width <= 100_000,
      let parsed = URLComponents(string: url), parsed.host != nil else { return false }
    let path = parsed.path.lowercased()
    guard ![".gif", ".apng", ".webp", ".avif"].contains(where: path.hasSuffix) else { return false }
    for item in parsed.queryItems ?? [] where ["w", "width"].contains(item.name.lowercased()) {
      if let value = item.value, let limit = Double(value), limit > 0, limit < points * scale { return false }
    }
    return true
  }

  static func previewHeight(width: Double, aspect: Double, long: Bool, viewport: Double) -> Double {
    let screen = viewport.isFinite && viewport > 0 ? viewport : 800
    if long || (aspect > 0 && aspect < 1 / 2.4) { return max(44, min(260, screen * 0.34)) }
    let ratio = aspect.isFinite && aspect > 0 ? aspect : 16.0 / 9
    return max(44, min(width / ratio, screen * 0.62, 520))
  }

  static func validated(_ width: Double, _ height: Double) -> (width: Double, height: Double) {
    let valid: ClosedRange<Double> = 1...100_000
    guard valid.contains(width), valid.contains(height) else { return (0, 0) }
    return (width, height)
  }
}
