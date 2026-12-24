import AppKit
import IOKit.hidsystem
import Testing

@testable import SpeakeyCore

@Test func quartzModifierFlagsMatchSDK() {
  let pairs: [(CGEventFlags, NSEvent.ModifierFlags, UInt16, Int32, UInt16, Int32)] = [
    (.maskAlternate, .option, 61, NX_DEVICERALTKEYMASK, 58, NX_DEVICELALTKEYMASK),
    (.maskControl, .control, 62, NX_DEVICERCTLKEYMASK, 59, NX_DEVICELCTLKEYMASK),
    (.maskShift, .shift, 60, NX_DEVICERSHIFTKEYMASK, 56, NX_DEVICELSHIFTKEYMASK),
    (.maskCommand, .command, 54, NX_DEVICERCMDKEYMASK, 55, NX_DEVICELCMDKEYMASK),
  ]
  for (cg, ns, right, r, left, l) in pairs {
    #expect(cg.rawValue == ns.rawValue)
    for (key, bit, other) in [(right, r, l), (left, l, r)] {
      let binding = HotkeyBinding(key: key, flags: [])
      func down(_ bits: Int32) -> Bool? {
        binding.edge(.flagsChanged, key, .init(rawValue: cg.rawValue | UInt64(bits)))
      }
      #expect(down(bit) == true)
      #expect(down(other) == false)
      #expect(down(bit | other) == true)
      #expect(down(0) == true)
      #expect(binding.edge(.flagsChanged, key, []) == false)
      #expect(binding.edge(.flagsChanged, 0, []) == nil)
    }
  }
  #expect(CGEventFlags.maskSecondaryFn.rawValue == NSEvent.ModifierFlags.function.rawValue)
  #expect(HotkeyBinding(key: 63, flags: []).edge(.flagsChanged, 63, .maskSecondaryFn) == true)
}

@Test func duplicateEdgesAndComboRelease() {
  var gate = HoldGate()
  gate.press(1)
  gate.press(1.13)
  #expect((gate.fire(1.15)) == true)
  #expect((!gate.fire(1.2)) == true)
  #expect((gate.release()) == true)
  #expect((!gate.release()) == true)
  let binding = HotkeyBinding(key: 9, flags: .command)
  #expect(binding.edge(.keyDown, 9, .maskCommand) == true)
  #expect(binding.edge(.keyUp, 1, .maskCommand) == nil)
  #expect(binding.edge(.flagsChanged, 55, []) == false)
  #expect(binding.edge(.keyUp, 9, []) == false)
}

@Test func listenerReadinessRequiresLiveTapAndPermissions() {
  #expect(HotkeyStatus(ax: false, listen: true, secure: false, enabled: true) == .accessibility)
  #expect(HotkeyStatus(ax: true, listen: false, secure: false, enabled: true) == .input)
  #expect(HotkeyStatus(ax: true, listen: true, secure: true, enabled: true) == .secure)
  #expect(HotkeyStatus(ax: true, listen: true, secure: false, enabled: false) == .unavailable)
  #expect(HotkeyStatus(ax: true, listen: true, secure: false, enabled: true) == .listening)
}

@Test func quartzRightOptionEventWithoutPosting() throws {
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: true))
  event.type = .flagsChanged
  event.flags = .init(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK))
  let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
  let binding = HotkeyBinding(key: Preferences().key, flags: [])
  #expect(binding.edge(event.type, code, event.flags) == true)
  event.flags = []
  #expect(binding.edge(event.type, code, event.flags) == false)
}

@Test func secureInputBlocksEvenWithoutAXFocus() {
  #expect(
    TextInjector.route(
      bundleID: "com.example", deny: [], safeFocus: nil, sameFocus: false, secureInput: true)
      == .blocked)
}

@Test func onlyConfiguredModifierEdgesCanEndAnActiveHold() {
  let binding = HotkeyBinding(key: 61, flags: [])
  #expect(binding.edge(.keyDown, 1, .maskAlternate, active: true) == nil)
  #expect(binding.edge(.keyDown, 1, .maskAlternate) == false)
  #expect(binding.edge(.flagsChanged, 58, .maskAlternate, active: true) == nil)
  #expect(binding.edge(.flagsChanged, 61, [], active: true) == false)
}

@Test func localCopiesCannotRestartReleasedHold() {
  var delivery = HotkeyDelivery()
  let edges = [(100, true), (100, true), (200, false), (100, true), (200, false), (300, true)]
  let accepted = edges.map { delivery.accept(timestamp: UInt64($0.0), down: $0.1) }
  #expect(accepted == [true, false, true, false, false, true])
}

@Test func microphoneFirstUseNeverInjectsIntoPermissionDialog() {
  #expect(MicrophoneStart.afterAuthorization(requested: true, inject: true, held: true) == .retry)
  #expect(MicrophoneStart.afterAuthorization(requested: true, inject: true, held: false) == .retry)
  #expect(MicrophoneStart.afterAuthorization(requested: true, inject: false, held: false) == .start)
  #expect(
    MicrophoneStart.afterAuthorization(requested: false, inject: true, held: false) == .released)
  #expect(MicrophoneStart.afterAuthorization(requested: false, inject: true, held: true) == .start)
}

@Test func tripleDeliveryProducesOneHoldAndOneRelease() {
  var delivery = HotkeyDelivery()
  var gate = HoldGate()
  var actions = [Bool]()
  for (time, down) in [
    (100, true), (100, true), (100, true), (300, false), (100, true), (300, false), (300, false),
  ] {
    guard delivery.accept(timestamp: UInt64(time), down: down) else { continue }
    if down {
      gate.press(0)
      if gate.fire(0.15) { actions.append(true) }
    } else if gate.release() {
      actions.append(false)
    }
  }
  #expect(actions == [true, false])
}

@Test func tapToggleGateSoloTapVsComboAndDefaultMode() throws {
  var gate = TapToggleGate()
  // Clean solo tap toggles immediately on release.
  gate.press(1.0)
  #expect(gate.isPressed)
  #expect(gate.release(1.08) == true)
  #expect(!gate.isPressed)
  // Holding modifier while pressing another key is a combo, not a dictation toggle.
  gate.press(2.0)
  gate.markDirty()
  #expect(gate.release(2.15) == false)
  // Excessively long hold does not accidentally toggle on release.
  gate.press(3.0)
  #expect(gate.release(5.0) == false)
  // Default trigger mode is tap-to-toggle and persists hold mode round-trip.
  var prefs = Preferences()
  #expect(prefs.effectiveTriggerMode == .toggle)
  prefs.triggerMode = .hold
  let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
  #expect(decoded.effectiveTriggerMode == .hold)
}
