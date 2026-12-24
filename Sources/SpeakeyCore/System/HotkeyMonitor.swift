import AppKit
@preconcurrency import ApplicationServices
import Carbon
import os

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

/// Clean solo-tap state machine for tap-to-toggle dictation:
/// tapping the trigger key alone toggles recording, while combining it with any other key
/// (e.g. Option+C / Option+Tab) marks the press dirty and never misfires.
public struct TapToggleGate: Sendable {
  public init() {}
  private var pressedAt: TimeInterval?
  private var dirty = false
  public var isPressed: Bool { pressedAt != nil }
  public mutating func press(_ now: TimeInterval) {
    if pressedAt == nil {
      pressedAt = now
      dirty = false
    }
  }
  public mutating func markDirty() {
    if pressedAt != nil { dirty = true }
  }
  public mutating func release(_ now: TimeInterval, maxDuration: TimeInterval = 1.5) -> Bool {
    defer {
      pressedAt = nil
      dirty = false
    }
    guard let start = pressedAt, !dirty else { return false }
    return now - start >= 0 && now - start <= maxDuration
  }
  public mutating func reset() {
    pressedAt = nil
    dirty = false
  }
}

public enum HotkeyAction: Equatable, Sendable {
  case start, stop, toggle, cancel
}

public enum HotkeyStatus: String, Sendable {
  case accessibility = "需授权辅助功能"
  case input = "需授权输入监控"
  case secure = "安全输入中 · 暂停"
  case unavailable = "全局监听未连接"
  case listening = "监听中 · 待命"
  case verified = "已收到全局热键"

  public var connected: Bool { self == .listening || self == .verified }

  init(ax: Bool, listen: Bool, secure: Bool, enabled: Bool) {
    if !ax {
      self = .accessibility
    } else if !listen {
      self = .input
    } else if secure {
      self = .secure
    } else {
      self = enabled ? .listening : .unavailable
    }
  }
}

// The local monitor may receive a delayed copy after Quartz has delivered the release.
// Keep only the edge and monotonic time, never keyboard content.
struct HotkeyDelivery {
  private var last: (timestamp: UInt64, down: Bool)?
  mutating func accept(timestamp: UInt64, down: Bool) -> Bool {
    guard timestamp != 0 else { return true }
    if let last, timestamp < last.timestamp || (timestamp == last.timestamp && down == last.down) {
      return false
    }
    last = (timestamp, down)
    return true
  }
}

struct HotkeyBinding: Equatable {
  let key: UInt16
  let flags: NSEvent.ModifierFlags

  // nil ignores unrelated edges. Both paths use Quartz key codes and NX device bits.
  func edge(
    _ type: CGEventType, _ code: UInt16, _ raw: CGEventFlags, fnState: Bool = false,
    active: Bool = false
  ) -> Bool? {
    let modifiers = NSEvent.ModifierFlags(rawValue: UInt(raw.rawValue))
    if flags.isEmpty {
      if type == .keyDown { return active ? nil : false }
      guard type == .flagsChanged, code == key else { return nil }
      return HotkeyMonitor.modifierPressed(key: key, flags: modifiers, keyState: fnState)
    }
    let mods = modifiers.intersection([.command, .option, .control, .shift])
    if type == .flagsChanged { return mods == flags ? nil : false }
    guard code == key else { return nil }
    return type == .keyDown && mods == flags
  }
}

@MainActor public final class HotkeyMonitor {
  public nonisolated static let syntheticEventMarker: Int64 = 0x5350_4B59 // "SPKY"
  public static let keys: [UInt16: String] = [
    63: "Fn", 58: "左 ⌥", 61: "右 ⌥", 55: "左 ⌘", 54: "右 ⌘", 59: "左 ⌃", 62: "右 ⌃", 56: "左 ⇧",
    60: "右 ⇧",
  ]
  private nonisolated static let sides:
    [UInt16: (flag: NSEvent.ModifierFlags, bit: UInt, other: UInt16)] = [
      59: (.control, 0x0001, 62), 62: (.control, 0x2000, 59),
      56: (.shift, 0x0002, 60), 60: (.shift, 0x0004, 56),
      55: (.command, 0x0008, 54), 54: (.command, 0x0010, 55),
      58: (.option, 0x0020, 61), 61: (.option, 0x0040, 58),
    ]

  public nonisolated static func modifierPressed(
    key: UInt16, flags: NSEvent.ModifierFlags, keyState: Bool
  ) -> Bool? {
    if key == 63 { return flags.contains(.function) || keyState }
    guard let side = sides[key], let opposite = sides[side.other] else { return nil }
    guard flags.contains(side.flag) else { return false }
    if flags.rawValue & side.bit != 0 { return true }
    if flags.rawValue & opposite.bit != 0 { return false }
    // Only the matching key's flagsChanged event can start a hold without device bits.
    return true
  }

  public static func requestAccessibilityPrompt() -> Bool {
    AXIsProcessTrustedWithOptions(
      [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
  }

  private let log = Logger(subsystem: "app.speakey.mac", category: "Hotkey")
  // The run loop borrows this context until disconnect(). A weak target also
  // covers the interval before an isolated deinit runs on the main actor.
  private final class TapContext {
    weak var target: HotkeyMonitor?
    init(_ target: HotkeyMonitor) { self.target = target }
  }
  private lazy var context = TapContext(self)
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?
  private var backup: Any?
  private var local: Any?
  private var binding: HotkeyBinding?
  private var mode = TriggerMode.toggle
  private var action: (@MainActor (HotkeyAction) -> Void)?
  private var feedback: (@MainActor (HotkeyStatus) -> Void)?
  private var gate = HoldGate()
  private var tapGate = TapToggleGate()
  private var delivery = HotkeyDelivery()
  private var recordingActive = false
  private var swallowNextRelease = false
  private var localHold = false
  private var timer: Task<Void, Never>?
  public private(set) var status = HotkeyStatus.unavailable
  public init() {}

  public func syncRecordingState(_ active: Bool) {
    recordingActive = active
    if !active {
      tapGate.reset()
    }
  }

  public nonisolated static var secureInput: Bool { IsSecureEventInputEnabled() }
  private var live: Bool {
    guard let tap, CFMachPortIsValid(tap) else { return false }
    return CGEvent.tapIsEnabled(tap: tap)
  }

  public func install(
    key: UInt16, flags: NSEvent.ModifierFlags = [],
    mode: TriggerMode = .toggle,
    feedback: @escaping @MainActor (HotkeyStatus) -> Void = { _ in },
    action: @escaping @MainActor (HotkeyAction) -> Void
  ) -> Bool {
    stop()
    self.mode = mode
    self.action = action
    self.feedback = feedback
    binding = HotkeyBinding(key: key, flags: flags)
    local = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) {
      [weak self] event in
      MainActor.assumeIsolated {
        guard let self, let cg = event.cgEvent else { return }
        self.consume(cg.type, cg, global: false)
      }
      return event
    }
    refresh()
    return status.connected
  }

  public func refresh() {
    let ax = AXIsProcessTrusted()
    let listen = CGPreflightListenEventAccess()
    let secure = Self.secureInput
    // AppKit can still deliver global events when Quartz cannot create a tap.
    // Its registration token alone never changes permission or readiness status.
    if ax && !secure && binding != nil {
      if backup == nil {
        backup = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) {
          [weak self] event in
          MainActor.assumeIsolated {
            guard let self, self.backup != nil, let cg = event.cgEvent else { return }
            self.consume(cg.type, cg, global: true)
          }
        }
      }
    } else {
      removeBackup()
    }
    let allowed = ax && listen && !secure
    let reconnecting = !live
    if !allowed || reconnecting {
      if tap != nil { disconnect() }
      if secure { release() }
      if allowed, binding != nil { connect() }
    }
    let next = HotkeyStatus(ax: ax, listen: listen, secure: secure, enabled: live)
    if status == .verified && next == .listening && !reconnecting { return }
    if next != status {
      log.info("ax=\(ax) listen=\(listen) secure=\(secure) enabled=\(self.live)")
      status = next
      feedback?(next)
    }
  }

  public func applicationResignedActive() {
    if localHold { release() }
  }

  private func connect() {
    let events: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
    let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: mask,
        callback: { _, type, event, context in
          if let context {
            MainActor.assumeIsolated {
              guard
                let monitor = Unmanaged<TapContext>.fromOpaque(context).takeUnretainedValue().target
              else { return }
              if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                monitor.recover()
              } else {
                monitor.consume(type, event, global: true)
              }
            }
          }
          return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(context).toOpaque()),
      let loopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
    else {
      log.error("tap creation failed")
      return
    }
    tap = port
    source = loopSource
    CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
  }

  private func recover() {
    log.warning("tap disabled")
    release()
    if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    status = .unavailable
    feedback?(status)
    refresh()
  }

  private func consume(_ type: CGEventType, _ event: CGEvent, global: Bool) {
    guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticEventMarker else {
      return
    }
    guard let binding,
      let code = UInt16(exactly: event.getIntegerValueField(.keyboardEventKeycode))
    else { return }
    // Bare Esc cancels an active dictation session in either mode.
    if type == .keyDown && code == 53
      && event.getIntegerValueField(.keyboardEventAutorepeat) == 0
    {
      let mods = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)).intersection([
        .command, .option, .control, .shift,
      ])
      if mods.isEmpty && delivery.accept(timestamp: event.timestamp, down: false) {
        tapGate.reset()
        action?(.cancel)
      }
      return
    }
    if mode == .toggle {
      consumeToggle(type, code: code, event: event, binding: binding, global: global)
      return
    }
    guard
      let down = binding.edge(
        type, code, event.flags,
        fnState: code == 63 && CGEventSource.keyState(.combinedSessionState, key: 63),
        active: gate.active)
    else { return }
    if global && down && !Self.secureInput && status == .listening {
      status = .verified
      feedback?(status)
    }
    if global && down { localHold = false }
    guard delivery.accept(timestamp: event.timestamp, down: down) else { return }
    if !down {
      release()
      return
    }
    guard timer == nil, !Self.secureInput,
      type != .keyDown || event.getIntegerValueField(.keyboardEventAutorepeat) == 0
    else { return }
    log.info("press key=\(code) global=\(global)")
    localHold = !global
    gate.press(ProcessInfo.processInfo.systemUptime)
    timer = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
      guard let self, !Task.isCancelled, self.gate.fire(ProcessInfo.processInfo.systemUptime) else {
        return
      }
      self.log.info("hold")
      self.action?(.start)
    }
  }

  private func consumeToggle(
    _ type: CGEventType, code: UInt16, event: CGEvent, binding: HotkeyBinding, global: Bool
  ) {
    // Combo shortcut (e.g. Option+V): trigger directly on keyDown.
    if !binding.flags.isEmpty {
      guard let down = binding.edge(type, code, event.flags) else { return }
      guard delivery.accept(timestamp: event.timestamp, down: down) else { return }
      guard down, !Self.secureInput,
        event.getIntegerValueField(.keyboardEventAutorepeat) == 0
      else { return }
      if global && status == .listening {
        status = .verified
        feedback?(status)
      }
      log.info("toggle combo key=\(code) global=\(global)")
      action?(.toggle)
      return
    }
    // Single modifier key (e.g. Right Option): any other key pressed while held marks it a combo.
    if type == .keyDown || (type == .flagsChanged && code != binding.key) {
      tapGate.markDirty()
      return
    }
    guard type == .flagsChanged && code == binding.key,
      let down = binding.edge(
        type, code, event.flags,
        fnState: code == 63 && CGEventSource.keyState(.combinedSessionState, key: 63),
        active: tapGate.isPressed || swallowNextRelease)
    else { return }
    if global && down && !Self.secureInput && status == .listening {
      status = .verified
      feedback?(status)
    }
    guard delivery.accept(timestamp: event.timestamp, down: down) else { return }
    let now = ProcessInfo.processInfo.systemUptime
    // TypeZero-style instant stop on key-down when already recording; swallow that stop key's release!
    if swallowNextRelease {
      if !down {
        swallowNextRelease = false
        tapGate.reset()
        return
      }
      // Dropped release recovery: treat fresh press normally.
      swallowNextRelease = false
    }
    if down {
      guard !Self.secureInput, NSEvent.pressedMouseButtons == 0 else { return }
      if recordingActive {
        swallowNextRelease = true
        tapGate.reset()
        log.info("toggle instant-stop key=\(code) global=\(global)")
        action?(.toggle)
      } else {
        tapGate.press(now)
      }
    } else if NSEvent.pressedMouseButtons == 0 && tapGate.release(now) {
      log.info("toggle tap-start key=\(code) global=\(global)")
      action?(.toggle)
    } else {
      tapGate.reset()
    }
  }

  private func release() {
    tapGate.reset()
    swallowNextRelease = false
    guard timer != nil else { return }
    timer?.cancel()
    timer = nil
    localHold = false
    if gate.release() {
      log.info("release")
      action?(.stop)
    } else {
      log.info("short press")
    }
  }

  private func disconnect() {
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let tap { CFMachPortInvalidate(tap) }
    source = nil
    tap = nil
    release()
  }

  private func removeBackup() {
    guard let backup else { return }
    NSEvent.removeMonitor(backup)
    self.backup = nil
    if !localHold { release() }
  }

  public func stop() {
    removeBackup()
    if let local { NSEvent.removeMonitor(local) }
    local = nil
    disconnect()
    status = .unavailable
    delivery = HotkeyDelivery()
    binding = nil
    action = nil
    feedback = nil
  }

  isolated deinit { stop() }
}
