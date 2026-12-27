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
