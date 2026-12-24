public struct ToastState: Sendable {
  public static let duration: Duration = .milliseconds(2600)
  public private(set) var message = ""
  public private(set) var revision: UInt64 = 0
  public private(set) var deadline: ContinuousClock.Instant?
  public init() {}
  public mutating func show(_ value: String, at now: ContinuousClock.Instant = .now) {
    revision &+= 1
    message = value
    deadline = value.isEmpty ? nil : now.advanced(by: Self.duration)
  }
  public mutating func expire(_ ticket: UInt64, at now: ContinuousClock.Instant = .now) {
    guard ticket == revision, let deadline, now >= deadline else { return }
    show("", at: now)
  }
}
