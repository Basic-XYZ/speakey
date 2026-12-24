import AppKit
import Testing

@testable import SpeakeyCore

@Test func sidedModifiersUseDeviceBitsBeforeSample() {
  let pairs: [(UInt16, UInt16, UInt, UInt, NSEvent.ModifierFlags)] = [
    (59, 62, 1, 0x2000, .control), (56, 60, 2, 4, .shift),
    (55, 54, 8, 16, .command), (58, 61, 32, 64, .option),
  ]
  for (left, right, l, r, general) in pairs {
    for (key, own, opposite) in [(left, l, r), (right, r, l)] {
      func pressed(_ bits: UInt, _ state: Bool) -> Bool? {
        HotkeyMonitor.modifierPressed(key: key, flags: .init(rawValue: bits), keyState: state)
      }
      #expect(pressed(general.rawValue | own, false) == true)
      #expect(pressed(general.rawValue | own | opposite, false) == true)
      #expect(pressed(general.rawValue | opposite, true) == false)
      #expect(pressed(general.rawValue, false) == true)
      #expect(pressed(own, true) == false)
      #expect(pressed(0, true) == false)
    }
  }
}

@Test func fnAndUnsupportedKeys() {
  #expect(HotkeyMonitor.modifierPressed(key: 63, flags: .function, keyState: false) == true)
  #expect(HotkeyMonitor.modifierPressed(key: 63, flags: [], keyState: true) == true)
  #expect(HotkeyMonitor.modifierPressed(key: 63, flags: [], keyState: false) == false)
  #expect(HotkeyMonitor.modifierPressed(key: 0, flags: .command, keyState: true) == nil)
}

@Test func injectionChecksPrivacyBeforeChoosingPaste() {
  func route(_ id: String, _ safe: Bool?, same: Bool = false) -> TextInjector.Route {
    TextInjector.route(
      bundleID: id, deny: ["com.example.private"], safeFocus: safe, sameFocus: same)
  }
  #expect(route("com.apple.Terminal", nil) == .paste)
  #expect(route("com.example.browser", true) == .paste)
  #expect(route("com.example.browser", true, same: true) == .direct)
  for id in ["", "com.apple.Passwords", "com.example.PRIVATE"] {
    #expect(route(id, nil) == .blocked)
    #expect(route(id, true, same: true) == .blocked)
  }
  for (role, subrole) in [("AXSecureTextField", ""), ("AXTextField", "AXSecureTextField")] {
    let safe = !Privacy.blocked("focus", role: role, subrole: subrole)
    #expect(route("com.example.browser", safe) == .blocked)
    #expect(route("com.example.browser", safe, same: true) == .blocked)
  }
}
