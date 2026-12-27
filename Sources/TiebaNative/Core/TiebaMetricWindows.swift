import Foundation

struct TiebaMetricWindows: Sendable {
  struct Window: Sendable {
    let start, end: Date
    let version: String
    let mixedVersions: Bool
    let cpuSeconds, gpuSeconds, peakBytes, hitchRatio: Double?
    let hitchUnit: String?
  }

  private(set) var samples: [Window] = []
  var maximumPeakBytes: Double? { samples.compactMap(\.peakBytes).max() }

  // 窗口按结束时间排列。单个重叠窗口无法拆分为独立时间段，拒绝汇总。
  func cumulativeSeconds(_ key: KeyPath<Window, Double?>) -> Double? {
    var previousEnd: Date?
    var total: Double?
    for window in samples {
      guard let seconds = window[keyPath: key], seconds.isFinite, seconds >= 0 else { continue }
      if let previousEnd, window.start < previousEnd { return nil }
      previousEnd = window.end
      total = (total ?? 0) + seconds
    }
    return total
  }

  mutating func insert(_ sample: Window) {
    guard sample.end > sample.start else { return }
    samples.removeAll {
      $0.start == sample.start && $0.end == sample.end && $0.version == sample.version
    }
    samples.append(sample)
    samples.sort { $0.end < $1.end }
    if samples.count > 64 { samples.removeFirst() }
  }
}
