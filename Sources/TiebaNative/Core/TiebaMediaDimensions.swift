/// 元数据必须来自同一组宽高，缺失时由展示层决定占位，不猜测原图尺寸。
nonisolated enum TiebaMediaDimensions {
  static func validated(_ width: Double, _ height: Double) -> (width: Double, height: Double) {
    let valid: ClosedRange<Double> = 1...100_000
    guard valid.contains(width), valid.contains(height) else { return (0, 0) }
    return (width, height)
  }
}
