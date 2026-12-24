import AppKit

@MainActor public struct TextInjector {
  enum Route { case blocked, direct, paste }
  nonisolated static func route(
    bundleID: String, deny: Set<String>, safeFocus: Bool?, sameFocus: Bool, secureInput: Bool = false
  ) -> Route {
    guard !secureInput, !Privacy.blocked(bundleID, deny: deny), safeFocus != false else { return .blocked }
    return safeFocus == true && sameFocus ? .direct : .paste
  }

  private let bundleID: String
  private let deny: Set<String>
  private let focus: AXUIElement?
  public let pid: pid_t
  private let selection: CFRange?
  private func stillFocused() -> Bool {
    guard !HotkeyMonitor.secureInput, let focus, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let current = Self.focused(), CFEqual(current, focus)
    else { return false }
    return Accessibility.safe(current)
  }
  public func monitorEdit(of text: String, scope: Scope) async -> Term? {
    var owner: pid_t = 0
    guard let focus, let selection, AXUIElementGetPid(focus, &owner) == .success, owner == pid,
      stillFocused(), text.utf16.count <= 2048,
      let count = Accessibility.value(focus, kAXNumberOfCharactersAttribute) as? Int,
      Accessibility.substring(focus, selection.location, text.utf16.count) == text
    else { return nil }
    let end = ContinuousClock.now.advanced(by: .seconds(12))
    var last = text
    var stable = 0
    while ContinuousClock.now < end && !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled, ContinuousClock.now < end, stillFocused(),
        let newCount = Accessibility.value(focus, kAXNumberOfCharactersAttribute) as? Int,
        let cursor = Accessibility.range(focus)
      else { return nil }
      let length = text.utf16.count + newCount - count
      guard length > 0, abs(length - text.utf16.count) <= 48,
        cursor.location >= selection.location, cursor.location <= selection.location + length,
        let edited = Accessibility.substring(focus, selection.location, length)
      else { return nil }
      if last != edited {
        last = edited
        stable = 0
        continue
      }
      stable += 1
      if stable >= 3 && edited != text,
        let candidate = PassiveLearner.candidate(text, edited, scope: scope)
      {
        return candidate
      }
    }
    return nil
  }
  private static func focused() -> AXUIElement? {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.1)
    var item: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        system, kAXFocusedUIElementAttribute as CFString, &item) == .success,
      let item, CFGetTypeID(item) == AXUIElementGetTypeID()
    else { return nil }
    let focus = item as! AXUIElement
    AXUIElementSetMessagingTimeout(focus, 0.1)
    return focus
  }
  // The native field editor also works before accessibility permission is granted.
  public static func hasEditableFocusInCurrentApp() -> Bool {
    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
      return true
    }
    guard let element = focused(),
      let role = Accessibility.value(element, kAXRoleAttribute) as? String
    else { return false }
    return [kAXTextFieldRole, kAXTextAreaRole, kAXSecureTextFieldSubrole].contains(role)
  }

  public static var protectedLocalFocus: Bool {
    guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
    return editor.delegate is NSSecureTextField
  }

  public init?(deny: Set<String> = []) {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      let id = app.bundleIdentifier, !Privacy.blocked(id, deny: deny)
    else { return nil }
    if app.processIdentifier == getpid(), Self.protectedLocalFocus { return nil }
    let element = Self.focused()
    guard
      Self.route(
        bundleID: id, deny: deny, safeFocus: element.map(Accessibility.safe), sameFocus: false, secureInput: HotkeyMonitor.secureInput)
        != .blocked
    else { return nil }
    pid = app.processIdentifier
    bundleID = id
    self.deny = deny
    focus = element
    selection = element.flatMap(Accessibility.range)
  }

  private func checkedRoute() throws -> Route {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier == pid, app.bundleIdentifier == bundleID,
      pid != getpid() || !Self.protectedLocalFocus
    else { throw CocoaError(.userCancelled) }
    let current = Self.focused()
    let same = if let focus, let current { CFEqual(current, focus) } else { false }
    let route = Self.route(
      bundleID: bundleID, deny: deny, safeFocus: current.map(Accessibility.safe), sameFocus: same, secureInput: HotkeyMonitor.secureInput)
    guard route != .blocked else { throw CocoaError(.userCancelled) }
    return route
  }

  public func insert(_ text: String) async throws {
    if try checkedRoute() == .direct, let focus,
      AXUIElementSetAttributeValue(focus, kAXSelectedTextAttribute as CFString, text as CFString)
        == .success
    {
      return
    }
    let board = NSPasteboard.general
    let before = board.changeCount
    let items = try (board.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
          throw CocoaError(.fileReadUnknown)
        }
      }
      return copy
    }
    _ = try checkedRoute()
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false),
      board.changeCount == before
    else { throw CocoaError(.userCancelled) }
    board.clearContents()
    guard board.setString(text, forType: .string) else {
      board.writeObjects(items)
      throw CocoaError(.fileWriteUnknown)
    }
    let version = board.changeCount
    defer {
      if board.changeCount == version {
        board.clearContents()
        if !items.isEmpty { board.writeObjects(items) }
      }
    }
    for event in [down, up] {
      event.flags = .maskCommand
      event.post(tap: .cghidEventTap)
    }
    try await Task.sleep(for: .milliseconds(350))
  }
}
