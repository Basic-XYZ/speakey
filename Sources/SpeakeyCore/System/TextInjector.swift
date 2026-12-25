import AppKit
import Carbon.HIToolbox
import os

public enum InjectionOutcome: Equatable, Sendable {
  case inserted
  case copiedFallback
}

@MainActor public struct TextInjector {
  private static let log = Logger(subsystem: "app.speakey.mac", category: "Injector")
  private nonisolated static let manualAXLock = NSLock()
  private nonisolated(unsafe) static var manualAXEnabledPIDs = Set<pid_t>()
  private static var clipboardRestoreGeneration: UInt64 = 0
  private static var pendingClipboardRestore: Task<Void, Never>?
  private static var preservedOriginalSnapshot: (items: [NSPasteboardItem], writtenChangeCount: Int)?

  enum Route { case blocked, direct, paste }

  /// Known native macOS Cocoa text engines where `kAXSelectedTextAttribute` is reliable.
  /// Electron / Chromium / Qt / WebView apps (Orca, Cursor, VS Code, Chrome, WeChat, Slack, Feishu)
  /// frequently return `.success` from `kAXSelectedTextAttribute` while silently dropping the text,
  /// so they must use clipboard-snapshot-preserving Cmd+V instead.
  nonisolated static func supportsDirectAXInsert(_ bundleID: String) -> Bool {
    let id = bundleID.lowercased()
    return [
      "com.apple.textedit", "com.apple.notes", "com.apple.mail", "com.apple.mobilesms",
      "com.apple.pages", "com.apple.dt.xcode",
    ].contains(id)
  }

  nonisolated static func isSlowRichEditor(_ bundleID: String) -> Bool {
    let id = bundleID.lowercased()
    return [
      "wechat", "xinwechat", "tencent.qq", "orca", "electron", "cursor", "vscode", "feishu",
      "lark", "slack", "notion", "chrome", "arc", "edge",
    ].contains { id.contains($0) }
  }

  nonisolated static func route(
    bundleID: String, deny: Set<String>, safeFocus: Bool?, sameFocus: Bool,
    secureInput: Bool = false
  ) -> Route {
    guard !secureInput, !Privacy.blocked(bundleID, deny: deny), safeFocus != false else {
      return .blocked
    }
    return safeFocus == true && sameFocus ? .direct : .paste
  }

  private let bundleID: String
  private let deny: Set<String>
  private let focus: AXUIElement?
  public let pid: pid_t
  private let selection: CFRange?

  private func stillFocused() -> Bool {
    guard !HotkeyMonitor.secureInput, let focus,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let current = Self.focused(), CFEqual(current, focus)
    else { return false }
    return Accessibility.safe(current)
  }

  public func monitorEdit(of text: String, scope: Scope) async -> Term? {
    var owner: pid_t = 0
    guard let focus, AXUIElementGetPid(focus, &owner) == .success, owner == pid,
      !text.isEmpty, text.utf16.count <= 2048
    else { return nil }

    enum Anchor {
      case parameterized(location: Int, initialTotalCount: Int)
      case fullValue(prefix: String, suffix: String)
    }

    func resolveAnchor() -> Anchor? {
      guard stillFocused() else { return nil }
      if let selection,
        let count = Accessibility.value(focus, kAXNumberOfCharactersAttribute) as? Int,
        Accessibility.substring(focus, selection.location, text.utf16.count) == text
      {
        return .parameterized(location: selection.location, initialTotalCount: count)
      }
      // Fallback for Electron / Chromium / WeChat / WebView editors where parameterized range queries
      // return nil while `kAXValueAttribute` exposes the text buffer cleanly.
      guard let full = Accessibility.value(focus, kAXValueAttribute) as? String,
        !full.isEmpty, full.utf16.count <= 8192, !Privacy.sensitive(full),
        let range = full.range(of: text, options: .backwards)
      else { return nil }
      return .fullValue(prefix: String(full[..<range.lowerBound]), suffix: String(full[range.upperBound...]))
    }

    // Allow up to ~240ms for asynchronous Cmd+V paste events to settle into the target app's AX tree.
    var anchor = resolveAnchor()
    for _ in 0..<4 where anchor == nil && !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(60))
      anchor = resolveAnchor()
    }
    guard let anchor else { return nil }

    func readCurrentSegment() -> String? {
      switch anchor {
      case .parameterized(let loc, let initialCount):
        guard let newCount = Accessibility.value(focus, kAXNumberOfCharactersAttribute) as? Int,
          let cursor = Accessibility.range(focus)
        else { return nil }
        let length = text.utf16.count + newCount - initialCount
        guard length > 0, abs(length - text.utf16.count) <= 48,
          cursor.location >= loc, cursor.location <= loc + length
        else { return nil }
        return Accessibility.substring(focus, loc, length)
      case .fullValue(let prefix, let suffix):
        guard let full = Accessibility.value(focus, kAXValueAttribute) as? String,
          !full.isEmpty, full.utf16.count <= 8192,
          full.hasPrefix(prefix), full.hasSuffix(suffix)
        else { return nil }
        let startIdx = full.index(full.startIndex, offsetBy: prefix.count)
        let endIdx = full.index(full.endIndex, offsetBy: -suffix.count)
        guard startIdx < endIdx else { return nil }
        let slice = String(full[startIdx..<endIdx])
        guard abs(slice.utf16.count - text.utf16.count) <= 48 else { return nil }
        return slice
      }
    }

    let end = ContinuousClock.now.advanced(by: .seconds(12))
    var last = text
    var stable = 0
    while ContinuousClock.now < end && !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled, ContinuousClock.now < end, stillFocused(),
        let edited = readCurrentSegment()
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

  private nonisolated static func enableManualAccessibilityIfNeeded(
    appElem: AXUIElement, pid: pid_t
  ) {
    manualAXLock.lock()
    let already = manualAXEnabledPIDs.contains(pid)
    if !already {
      if manualAXEnabledPIDs.count > 64 { manualAXEnabledPIDs.removeAll() }
      manualAXEnabledPIDs.insert(pid)
    }
    manualAXLock.unlock()
    if !already {
      _ = AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
  }

  private nonisolated static func axElementQuartzRect(_ elem: AXUIElement) -> CGRect? {
    guard let posVal = Accessibility.value(elem, kAXPositionAttribute),
      let sizeVal = Accessibility.value(elem, kAXSizeAttribute),
      CFGetTypeID(posVal) == AXValueGetTypeID(),
      CFGetTypeID(sizeVal) == AXValueGetTypeID()
    else { return nil }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
      AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz),
      sz.width > 1, sz.height > 1
    else { return nil }
    return CGRect(origin: pt, size: sz)
  }

  /// Converts a Quartz top-left rect to Cocoa bottom-left pill origin directly beneath the caret/field
  /// (flipping above when near the bottom of the visible screen).
  public nonisolated static func anchorPillCocoaOrigin(
    forQuartzRect qRect: CGRect,
    pillSize: CGSize,
    screens: [(frame: CGRect, visibleFrame: CGRect)],
    gap: CGFloat = 10
  ) -> CGPoint? {
    guard let primary = screens.first else { return nil }
    let primaryHeight = primary.frame.height
    let cocoaBottomY = primaryHeight - qRect.maxY
    let cocoaTopY = primaryHeight - qRect.minY
    let anchorCenter = CGPoint(x: qRect.midX, y: (cocoaBottomY + cocoaTopY) * 0.5)
    let active = screens.first(where: { $0.frame.contains(anchorCenter) }) ?? primary
    let vf = active.visibleFrame

    let rawX = qRect.midX - pillSize.width * 0.5
    let belowY = cocoaBottomY - pillSize.height - gap
    let aboveY = cocoaTopY + gap
    let preferredY = (belowY >= vf.minY + 12) ? belowY : aboveY

    let clampedX = max(vf.minX + 8, min(vf.maxX - pillSize.width - 8, rawX))
    let clampedY = max(vf.minY + 12, min(vf.maxY - pillSize.height - 12, preferredY))
    return CGPoint(x: clampedX, y: clampedY)
  }

  /// Steady focused-window bottom anchor (never chases mouse movement or jumps to top titlebar).
  public nonisolated static func anchorWindowBottomCocoaOrigin(
    forWindowQuartzRect winQuartz: CGRect,
    pillSize: CGSize,
    primaryScreenHeight: CGFloat,
    visibleFrame vf: CGRect,
    horizontalRatio: CGFloat = 0.5,
    gap: CGFloat = 10
  ) -> CGPoint {
    let cocoaBottomY = primaryScreenHeight - winQuartz.maxY
    let anchorX = winQuartz.origin.x + winQuartz.width * horizontalRatio
    let rawX = anchorX - pillSize.width * 0.5
    let belowY = cocoaBottomY - pillSize.height - gap
    let preferredY = belowY >= vf.minY + 12 ? belowY : max(vf.minY + 14, cocoaBottomY + 14)
    let clampedX = max(vf.minX + 8, min(vf.maxX - pillSize.width - 8, rawX))
    let clampedY = max(vf.minY + 12, min(vf.maxY - pillSize.height - 12, preferredY))
    return CGPoint(x: clampedX, y: clampedY)
  }

  /// DictaZero-grade 3-tier caret/input-box anchor cascade (safe to run on a background utility queue):
  /// - Tier 1: Exact AX text caret bounds (`kAXBoundsForRange`)
  /// - Tier 2: Focused text-input element frame (`kAXPosition` + `kAXSize`) for Electron/Chromium/Orca/Chrome
  /// - Tier 3: Steady focused-window bottom anchor
  public nonisolated static func caretAnchorOrigin(
    pillSize: CGSize,
    frontPID: pid_t,
    bundleID: String,
    appName: String,
    screens: [(frame: CGRect, visibleFrame: CGRect)]
  ) -> CGPoint? {
    guard AXIsProcessTrusted(), frontPID > 0, !screens.isEmpty,
      !Privacy.blocked(bundleID)
    else { return nil }

    let appElem = AXUIElementCreateApplication(frontPID)
    AXUIElementSetMessagingTimeout(appElem, 0.080)
    enableManualAccessibilityIfNeeded(appElem: appElem, pid: frontPID)

    if let elem = Accessibility.element(appElem, kAXFocusedUIElementAttribute) {
      AXUIElementSetMessagingTimeout(elem, 0.080)

      // Tier 1: Exact caret bounds
      if let rangeVal = Accessibility.value(elem, kAXSelectedTextRangeAttribute) {
        var boundsRef: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
          elem, kAXBoundsForRangeParameterizedAttribute as CFString, rangeVal, &boundsRef
        ) == .success, let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() {
          var quartzRect = CGRect.zero
          if AXValueGetValue(boundsRef as! AXValue, .cgRect, &quartzRect),
            quartzRect.height >= 4, quartzRect.height <= 220,
            quartzRect.origin.x != 0 || quartzRect.origin.y != 0,
            let origin = anchorPillCocoaOrigin(
              forQuartzRect: quartzRect, pillSize: pillSize, screens: screens, gap: 10)
          {
            return origin
          }
        }
      }

      // Tier 2: Focused input box rect (ideal for Electron/Chromium/Orca/Cursor/Chrome/Feishu)
      if let elemRect = axElementQuartzRect(elem),
        elemRect.width >= 40, elemRect.height >= 16, elemRect.height <= 560,
        let origin = anchorPillCocoaOrigin(
          forQuartzRect: elemRect, pillSize: pillSize, screens: screens, gap: 8)
      {
        return origin
      }
    }

    // Tier 3: Steady focused-window bottom anchor
    if let winElem = Accessibility.element(appElem, kAXFocusedWindowAttribute),
      let winQuartz = axElementQuartzRect(winElem),
      let primary = screens.first
    {
      let primaryHeight = primary.frame.height
      let winCocoaCenter = CGPoint(x: winQuartz.midX, y: primaryHeight - winQuartz.midY)
      let active = screens.first(where: { $0.frame.contains(winCocoaCenter) }) ?? primary
      let lower = (bundleID + " " + appName).lowercased()
      let isWeChatSplit =
        (lower.contains("wechat") || lower.contains("xinwechat") || lower.contains("微信"))
        && winQuartz.width >= 680
      return anchorWindowBottomCocoaOrigin(
        forWindowQuartzRect: winQuartz,
        pillSize: pillSize,
        primaryScreenHeight: primaryHeight,
        visibleFrame: active.visibleFrame,
        horizontalRatio: isWeChatSplit ? 0.64 : 0.50,
        gap: 10
      )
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

  /// True only when an active password / secure-text input field currently holds focus.
  public static var isCurrentFocusPasswordField: Bool {
    if HotkeyMonitor.secureInput || protectedLocalFocus { return true }
    guard let element = focused() else { return false }
    return !Accessibility.safe(element)
  }

  /// Detects Finder desktop / folder icon views where no text field (rename / search) is focused,
  /// so stop-time injection safely copies to clipboard instead of sending `⌘V` to file icons.
  public static func isDesktopFileViewWithoutTextFocus(_ bundleID: String) -> Bool {
    guard bundleID.lowercased() == "com.apple.finder" else { return false }
    guard let element = focused(),
      let role = Accessibility.value(element, kAXRoleAttribute) as? String
    else { return true }
    let editableRoles: Set<String> = [
      kAXTextFieldRole, kAXTextAreaRole, "AXSearchField", "AXComboBox",
    ]
    return !editableRoles.contains(role)
  }

  public init?(deny: Set<String> = []) {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      let id = app.bundleIdentifier, !Privacy.blocked(id, deny: deny)
    else { return nil }
    if app.processIdentifier == getpid(), Self.protectedLocalFocus { return nil }
    let appElem = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(appElem, 0.05)
    Self.enableManualAccessibilityIfNeeded(appElem: appElem, pid: app.processIdentifier)
    let element = Self.focused()
    guard
      Self.route(
        bundleID: id, deny: deny, safeFocus: element.map(Accessibility.safe), sameFocus: false,
        secureInput: HotkeyMonitor.secureInput)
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
      bundleID: bundleID, deny: deny, safeFocus: current.map(Accessibility.safe), sameFocus: same,
      secureInput: HotkeyMonitor.secureInput)
    guard route != .blocked else { throw CocoaError(.userCancelled) }
    return route
  }

  /// Bounded (`8 MiB`) best-effort snapshot of the user's current clipboard items — prioritizes
  /// compact types first and skips huge raw TIFF blobs so screenshots never stall the main thread.
  static func snapshotClipboard(_ board: NSPasteboard, maxTotalBytes: Int = 8 * 1024 * 1024)
    -> [NSPasteboardItem]
  {
    var remaining = maxTotalBytes
    let preferredFirst: Set<NSPasteboard.PasteboardType> = [
      .string, .rtf, .html, .URL, .fileURL, .png,
    ]
    return (board.pasteboardItems ?? []).compactMap { item in
      let copy = NSPasteboardItem()
      var copiedAny = false
      var hasCompactImage = false
      let orderedTypes = item.types.sorted { a, b in
        let aPref = preferredFirst.contains(a)
        let bPref = preferredFirst.contains(b)
        if aPref != bPref { return aPref }
        return a.rawValue < b.rawValue
      }
      for type in orderedTypes {
        if type == .tiff && hasCompactImage { continue }
        guard remaining > 0, let data = item.data(forType: type), data.count <= remaining else {
          continue
        }
        if copy.setData(data, forType: type) {
          remaining -= data.count
          copiedAny = true
          if type == .png { hasCompactImage = true }
        }
      }
      return copiedAny ? copy : nil
    }
  }

  /// Inserts text into the active input field using DictaZero's reliable universal pipeline:
  /// - Direct AX insert only for verified native Cocoa editors;
  /// - Universal clipboard-snapshot-preserving Cmd+V with `.privateState` event source,
  ///   `.cgSessionEventTap` delivery, synthetic-event marker, 35–55ms settle delay, and
  ///   generation-tagged 1.0–1.5s clipboard restoration;
  /// - If the user switched away from the target app while polishing, cleanly saves to clipboard
  ///   and returns `.copiedFallback` instead of throwing an error.
  @discardableResult
  public func insert(_ text: String) async throws -> InjectionOutcome {
    guard !text.isEmpty else { return .inserted }
    let currentRoute: Route
    do {
      currentRoute = try checkedRoute()
    } catch {
      // Focus switched away or became protected while waiting for ASR/LLM.
      guard !Privacy.blocked(bundleID, deny: deny) else { throw error }
      let board = NSPasteboard.general
      Self.pendingClipboardRestore?.cancel()
      Self.pendingClipboardRestore = nil
      Self.preservedOriginalSnapshot = nil
      board.clearContents()
      _ = board.setString(text, forType: .string)
      Self.log.info("focus-switched fallback to clipboard bundle=\(self.bundleID, privacy: .public)")
      return .copiedFallback
    }

    if currentRoute == .direct, Self.supportsDirectAXInsert(bundleID), let focus,
      AXUIElementSetAttributeValue(focus, kAXSelectedTextAttribute as CFString, text as CFString)
        == .success
    {
      Self.log.info("injected via direct-ax bundle=\(self.bundleID, privacy: .public)")
      return .inserted
    }

    let board = NSPasteboard.general
    let originalItems: [NSPasteboardItem]
    if let preserved = Self.preservedOriginalSnapshot,
      board.changeCount == preserved.writtenChangeCount
    {
      // Consecutive dictation before previous restore fired — keep the true original user clipboard!
      originalItems = preserved.items
    } else {
      originalItems = Self.snapshotClipboard(board)
    }

    Self.pendingClipboardRestore?.cancel()
    Self.pendingClipboardRestore = nil

    board.clearContents()
    guard board.setString(text, forType: .string) else {
      if !originalItems.isEmpty { board.writeObjects(originalItems) }
      throw CocoaError(.fileWriteUnknown)
    }
    let writtenChangeCount = board.changeCount
    Self.clipboardRestoreGeneration &+= 1
    let gen = Self.clipboardRestoreGeneration
    Self.preservedOriginalSnapshot = (originalItems, writtenChangeCount)

    let slowEditor = Self.isSlowRichEditor(bundleID)
    // Wait for macOS pboard + Electron/Chromium/Qt clipboard sync before posting Cmd+V.
    let prePasteMs = slowEditor ? 55 : 35
    do {
      try await Task.sleep(for: .milliseconds(prePasteMs))
    } catch {
      if Self.clipboardRestoreGeneration == gen, board.changeCount == writtenChangeCount {
        board.clearContents()
        if !originalItems.isEmpty { board.writeObjects(originalItems) }
        Self.preservedOriginalSnapshot = nil
      }
      throw error
    }

    // Verify target app is still frontmost right before firing Cmd+V; if user switched away
    // during those 35-55ms, keep text safely on clipboard without pasting into the wrong app.
    guard (try? checkedRoute()) != nil else {
      Self.preservedOriginalSnapshot = nil
      Self.log.info("focus-switched pre-paste fallback bundle=\(self.bundleID, privacy: .public)")
      return .copiedFallback
    }

    // Use `.privateState` so lingering physical Right-Option / Fn modifiers NEVER turn Cmd+V into Cmd+Opt+V!
    let source = CGEventSource(stateID: .privateState)
    guard
      let down = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
      let up = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
    else {
      throw CocoaError(.userCancelled)
    }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticEventMarker)
    up.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticEventMarker)
    down.post(tap: .cgSessionEventTap)
    up.post(tap: .cgSessionEventTap)
    Self.log.info("injected via cmd-v bundle=\(self.bundleID, privacy: .public) slow=\(slowEditor)")

    // Restore user's previous clipboard asynchronously after target app finishes reading pboard.
    let restoreDelayMs = slowEditor ? 1400 : 1000
    Self.pendingClipboardRestore = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(restoreDelayMs))
      guard !Task.isCancelled, Self.clipboardRestoreGeneration == gen else { return }
      let pb = NSPasteboard.general
      if pb.changeCount == writtenChangeCount {
        pb.clearContents()
        if !originalItems.isEmpty { pb.writeObjects(originalItems) }
      }
      Self.preservedOriginalSnapshot = nil
      Self.pendingClipboardRestore = nil
    }
    // Brief settle so the injected phase feedback matches visual insertion.
    try? await Task.sleep(for: .milliseconds(60))
    return .inserted
  }
}
