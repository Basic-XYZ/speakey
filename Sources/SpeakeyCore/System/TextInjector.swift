import AppKit

@MainActor public struct TextInjector {
  private let focus: AXUIElement
  private static func focused() -> AXUIElement? {
    var item: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &item) == .success,
      let item, CFGetTypeID(item) == AXUIElementGetTypeID()
    else { return nil }
    return (item as! AXUIElement)
  }
  public init?() {
    guard AXIsProcessTrusted(), let element = Self.focused() else { return nil }
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &role)
    guard role as? String != "AXSecureTextField" else { return nil }
    focus = element
  }
  public func insert(_ text: String) async throws {
    guard let current = Self.focused(), CFEqual(current, focus) else {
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
