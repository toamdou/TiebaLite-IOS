/// 每个活动独享。按提交开始时间限频，慢 IPC 返回时无需再等一个窗口。
struct TiebaSignActivityProgress<State: Equatable> {
  private var last: State
  private var next: Duration = .zero
  private(set) var pending: State?

  init(initial: State) { last = initial }

  mutating func offer(_ state: State) {
    // A 已提交，B 等待时又回到 A，撤销 B。
    pending = state == last ? nil : state
  }

  mutating func take(at elapsed: Duration) -> State? {
    guard elapsed >= next, let pending else { return nil }
    self.pending = nil
    last = pending
    next = elapsed + .milliseconds(500)
    return pending
  }

  func delay(at elapsed: Duration) -> Duration { max(.zero, next - elapsed) }
}
