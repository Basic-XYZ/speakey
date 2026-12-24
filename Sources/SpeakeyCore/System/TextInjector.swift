import AppKit

@MainActor public struct TextInjector {
  private let focus: AXUIElement
  private let pid: pid_t
  private let selection: CFRange?
  private func stillFocused() -> Bool {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let current = Self.focused(), CFEqual(current, focus)
    else { return false }
    return Accessibility.safe(current)
  }
  public func monitorEdit(of text: String, scope: Scope) async -> Term? {
    guard let selection, stillFocused(), text.utf16.count <= 2048,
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
    var item: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &item) == .success,
      let item, CFGetTypeID(item) == AXUIElementGetTypeID()
    else { return nil }
    return (item as! AXUIElement)
  }
  public init?(deny: Set<String> = []) {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      let id = app.bundleIdentifier,
      !Privacy.blocked(id, deny: deny), let element = Self.focused(), Accessibility.safe(element)
    else { return nil }
    var owner: pid_t = 0
    guard AXUIElementGetPid(element, &owner) == .success, owner == app.processIdentifier else {
      return nil
    }
    pid = owner
    selection = Accessibility.range(element)
    focus = element
  }
  public func insert(_ text: String) async throws {
    guard stillFocused() else {
      throw CocoaError(.userCancelled)
    }
    if AXUIElementSetAttributeValue(focus, kAXSelectedTextAttribute as CFString, text as CFString)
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
