import AppKit

public struct HoldGate {
  public init() {}
  private var start: TimeInterval?
  public private(set) var active = false
  public mutating func press(_ now: TimeInterval) { if start == nil { start = now } }
  public mutating func fire(_ now: TimeInterval) -> Bool {
    guard let start, !active, now - start >= 0.140 else { return false }
    active = true
    return true
  }
  public mutating func release() -> Bool {
    defer {
      start = nil
      active = false
    }
    return active
  }
}
@MainActor public final class HotkeyMonitor {
  public static let keys: [UInt16: String] = [
    63: "Fn", 58: "左 ⌥", 61: "右 ⌥", 55: "左 ⌘", 54: "右 ⌘", 59: "左 ⌃", 62: "右 ⌃", 56: "左 ⇧",
    60: "右 ⇧",
  ]
  private var tokens = [Any](), gate = HoldGate(), timer: Task<Void, Never>?
  public init() {}
  public func install(
    key: UInt16, flags: NSEvent.ModifierFlags = [], action: @escaping @MainActor (Bool) -> Void
  ) -> Bool {
    tokens.forEach { NSEvent.removeMonitor($0) }
    tokens = []
    timer?.cancel()
    timer = nil
    if gate.release() { action(false) }
    let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
    let handle: @MainActor (NSEvent) -> Void = { [weak self] event in
      guard let self else { return }
      let now = ProcessInfo.processInfo.systemUptime
      let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
      let down: Bool
      if flags.isEmpty {
        if event.type == .flagsChanged && event.keyCode == key {
          down = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key))
        } else if event.type == .keyDown || event.type == .flagsChanged {
          down = false
        } else {
          return
        }
      } else {
        if event.type == .flagsChanged && mods == flags { return }
        if event.type == .keyUp && event.keyCode != key { return }
        down = event.type == .keyDown && event.keyCode == key && mods == flags
      }
      if down {
        guard timer == nil else { return }
        gate.press(now)
        timer = Task {
          try? await Task.sleep(for: .milliseconds(140))
          if !Task.isCancelled && self.gate.fire(ProcessInfo.processInfo.systemUptime) {
            action(true)
          }
        }
      } else {
        timer?.cancel()
        timer = nil
        if gate.release() { action(false) }
      }
    }
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: mask,
      handler: { event in
        MainActor.assumeIsolated { handle(event) }
        return event
      })
    {
      tokens.append(local)
    }
    guard AXIsProcessTrusted(),
      let global = NSEvent.addGlobalMonitorForEvents(
        matching: mask, handler: { event in MainActor.assumeIsolated { handle(event) } })
    else { return false }
    tokens.append(global)
    return true
  }
}
