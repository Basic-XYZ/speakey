import AppKit
import ApplicationServices

public enum Privacy {
  public static func blocked(
    _ id: String, role: String = "", subrole: String = "", deny: Set<String> = []
  ) -> Bool {
    let key = id.lowercased()
    return key.isEmpty || role == "AXSecureTextField" || subrole == "AXSecureTextField"
      || [
        "1password", "agilebits", "bitwarden", "keepassxc", "com.apple.passwords", "keychainaccess",
        "keychain-access",
      ].contains(where: key.contains) || deny.contains(where: { $0.lowercased() == key })
  }
  public static func sensitive(_ value: String) -> Bool {
    value.range(
      of:
        #"(?i)(?:bearer\s+|sk[-_]|gh[pousr]_|AIza|AKIA|xox[baprs]-|-----BEGIN|api[ _-]?key|access[ _-]?token|password|passwd|密码|口令|secret|token\s*[:=]|[A-Za-z0-9_+/=-]{28,}|(?=\S*[a-z])(?=\S*\d)(?=\S*[^A-Za-z0-9\s])\S{8,})"#,
      options: .regularExpression) != nil
  }
  public static func clipboard(_ text: String, age: TimeInterval) -> String? {
    guard age >= 0, age < 60, text.utf8.count <= 16384, !sensitive(text) else { return nil }
    return String(text.prefix(400))
  }
}
public struct ContextSnapshot: Encodable, Sendable {
  public let bundleID: String, appName: String, windowTitle: String, nearby: String,
    messages: [String], identifiers: [String], clipboard: String?
  public let keywords: [String]
  public let filename: String?, workspace: String?
  private enum CodingKeys: String, CodingKey {
    case bundleID, appName, windowTitle, nearby, messages, identifiers, clipboard, filename,
      workspace
  }
  public init(
    bundleID: String, appName: String = "", windowTitle: String = "", nearby: String = "",
    messages: [String] = [], identifiers: [String] = [], clipboard: String? = nil,
    filename: String? = nil, workspace: String? = nil
  ) {
    self.filename = filename
    self.workspace = workspace
    self.bundleID = bundleID
    self.appName = appName
    self.windowTitle = windowTitle
    self.nearby = nearby
    self.messages = messages
    self.identifiers = identifiers
    self.clipboard = clipboard
    var result = identifiers
    for text in [windowTitle, nearby] + messages + [clipboard ?? ""] {
      result += Patterns.matches(#"[A-Za-z][A-Za-z0-9_]{1,39}|[\x{4e00}-\x{9fff}]{2,8}"#, text)
    }
    keywords = Array(result.prefix(100))
  }
}
public struct ContextCache: Sendable {
  private var data = [String: (Date, ContextSnapshot)](), order = [String]()
  public init() {}
  public mutating func clear() {
    data.removeAll()
    order.removeAll()
  }
  public mutating func expire(_ now: Date) {
    for key in order where now.timeIntervalSince(data[key]!.0) >= 90 {
      data[key] = nil
      order.removeAll { $0 == key }
    }
  }
  public mutating func put(_ value: ContextSnapshot, now: Date = Date()) {
    expire(now)
    let key = value.bundleID
    guard !Privacy.blocked(key) else { return }
    order.removeAll { $0 == key }
    order.append(key)
    data[key] = (now, value)
    if order.count > 5 { data[order.removeFirst()] = nil }
  }
  public mutating func get(_ id: String, now: Date = Date()) -> ContextSnapshot? {
    expire(now)
    guard let entry = data[id] else { return nil }
    order.removeAll { $0 == id }
    order.append(id)
    return entry.1
  }
}

enum Accessibility {
  static func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var item: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, key as CFString, &item) == .success else { return nil }
    return item
  }
  static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
    guard let item = value(e, key), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
    return (item as! AXUIElement)
  }
  static func safe(_ e: AXUIElement) -> Bool {
    guard let role = value(e, kAXRoleAttribute) as? String else { return false }
    var sub: CFTypeRef?
    let code = AXUIElementCopyAttributeValue(e, kAXSubroleAttribute as CFString, &sub)
    guard [.success, .attributeUnsupported, .noValue].contains(code) else { return false }
    return !Privacy.blocked("focus", role: role, subrole: sub as? String ?? "")
  }
  static func range(_ e: AXUIElement) -> CFRange? {
    guard let item = value(e, kAXSelectedTextRangeAttribute),
      CFGetTypeID(item) == AXValueGetTypeID()
    else { return nil }
    var range = CFRange()
    guard AXValueGetValue(item as! AXValue, .cfRange, &range), range.location >= 0,
      range.length >= 0
    else { return nil }
    return range
  }
  static func substring(_ e: AXUIElement, _ location: Int, _ count: Int) -> String? {
    guard count > 0 else { return "" }
    var range = CFRange(location: location, length: count)
    guard let arg = AXValueCreate(.cfRange, &range) else { return nil }
    var result: CFTypeRef?
    guard
      AXUIElementCopyParameterizedAttributeValue(
        e, kAXStringForRangeParameterizedAttribute as CFString, arg, &result) == .success
    else { return nil }
    return result as? String
  }
  static func nearby(_ e: AXUIElement) -> String {
    guard let range = range(e), let length = value(e, kAXNumberOfCharactersAttribute) as? Int,
      range.location <= length, range.length <= length - range.location
    else { return "" }
    let before = max(0, range.location - 300)
    let after = range.location + range.length
    let a = substring(e, before, range.location - before) ?? ""
    let b = substring(e, after, min(300, length - after)) ?? ""
    let text = String(a.suffix(150)) + String(b.prefix(150))
    return Privacy.sensitive(text) ? "" : text
  }
}

public struct ContextOptions: Equatable, Sendable {
  public let input: Bool, docs: Bool, chat: Bool, code: Bool, clipboard: Bool, deny: Set<String>
  public init(
    input: Bool = true, docs: Bool = false, chat: Bool = false, code: Bool = false,
    clipboard: Bool = false, deny: Set<String> = []
  ) {
    self.input = input
    self.docs = docs
    self.chat = chat
    self.code = code
    self.clipboard = clipboard
    self.deny = deny
  }
}
@MainActor public final class ContextHarvester {
  private var cache = ContextCache(), options = ContextOptions(), change: Int?, clipDate: Date?,
    generation = 0
  private var loop: Task<Void, Never>?
  private var active: String?
  public init() {}
  public func configure(_ new: ContextOptions) {
    if new != options {
      options = new
      generation += 1
      cache.clear()
      change = nil
      clipDate = nil
      active = nil
    }
    guard loop == nil else { return }
    loop = Task { [weak self] in
      while !Task.isCancelled, let self {
        await self.refresh()
        try? await Task.sleep(for: .milliseconds(650))
      }
    }
  }
  public func snapshot(_ id: String) -> ContextSnapshot? {
    guard !HotkeyMonitor.secureInput, id == active, let entry = cache.get(id) else { return nil }
    if entry.clipboard != nil && (clipDate?.timeIntervalSinceNow ?? -60) <= -60 { return nil }
    return entry
  }
  private func refresh() async {
    cache.expire(Date())
    guard !HotkeyMonitor.secureInput, options.input || options.docs || options.chat || options.code || options.clipboard,
      let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
      id != Bundle.main.bundleIdentifier, AXIsProcessTrusted(),
      !Privacy.blocked(id, deny: options.deny)
    else {
      active = nil
      change = nil
      clipDate = nil
      cache.clear()
      return
    }
    let version = generation
    let settings = options
    let pid = app.processIdentifier
    let name = app.localizedName ?? ""
    let result = await Task.detached(priority: .utility) { Self.scan(pid, id, name, settings) }
      .value
    guard !HotkeyMonitor.secureInput, version == generation, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let result
    else {
      active = nil
      cache.clear()
      change = nil
      clipDate = nil
      return
    }
    var clip: String?
    if settings.clipboard {
      let board = NSPasteboard.general
      if change != board.changeCount {
        clipDate = change == nil ? nil : Date()
        change = board.changeCount
      }
      if let date = clipDate, -date.timeIntervalSinceNow < 60,
        board.types?.contains(.string) == true, let value = board.string(forType: .string)
      {
        clip = Privacy.clipboard(value, age: -date.timeIntervalSinceNow)
      }
    }
    cache.put(
      ContextSnapshot(
        bundleID: id, appName: name, windowTitle: result.windowTitle, nearby: result.nearby,
        messages: result.messages, identifiers: result.identifiers, clipboard: clip,
        filename: result.filename, workspace: result.workspace))
    active = id
  }
  private nonisolated static func scan(
    _ pid: pid_t, _ id: String, _ name: String, _ options: ContextOptions
  ) -> ContextSnapshot? {
    guard !Privacy.blocked(id, deny: options.deny) else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.025)
    guard let focus = Accessibility.element(app, kAXFocusedUIElementAttribute),
      Accessibility.safe(focus)
    else { return nil }
    let near = options.input ? Accessibility.nearby(focus) : ""
    let scope = Self.scope(id, name)
    let screen = scope == .CODE ? options.code : scope == .CHAT ? options.chat : options.docs
    let window = screen ? Accessibility.element(app, kAXFocusedWindowAttribute) : nil
    let raw = window.flatMap { Accessibility.value($0, kAXTitleAttribute) as? String } ?? ""
    let title = Privacy.sensitive(raw) ? "" : String(raw.prefix(160))
    var messages = [String]()
    var tokens = [String]()
    var filename: String?
    var workspace: String?
    if let window {
      let visible = walk(window, excluding: options.input ? nil : focus)
      if scope != .CODE {
        messages = Array(visible.suffix(5))
      } else {
        let names = title.components(separatedBy: CharacterSet(charactersIn: "—–|/")).map {
          $0.trimmingCharacters(in: .whitespaces)
        }
        let parts = names.filter { !$0.isEmpty && $0 != name }
        filename = parts.first(where: { $0.contains(".") })
        workspace = parts.first(where: { $0 != filename })
        if let document = Accessibility.value(window, kAXDocumentAttribute) as? String,
          let url = URL(string: document), url.isFileURL, !Privacy.sensitive(url.lastPathComponent)
        {
          filename = url.lastPathComponent
          let folder = url.deletingLastPathComponent().lastPathComponent
          if workspace == nil && !Privacy.sensitive(folder) { workspace = folder }
        }
        tokens =
          [filename, workspace].compactMap { $0 }
          + Patterns.matches(
            #"\b(?:[a-zA-Z]+[A-Z][a-zA-Z0-9]*|[A-Za-z]+_\w+|[A-Z]{2,})\b"#,
            ([near] + visible).joined(separator: " "))
      }
    }
    guard Accessibility.safe(focus),
      let current = Accessibility.element(app, kAXFocusedUIElementAttribute),
      CFEqual(focus, current)
    else { return nil }
    return ContextSnapshot(
      bundleID: id, appName: name, windowTitle: title, nearby: near, messages: messages,
      identifiers: Array(tokens.prefix(40)), filename: filename, workspace: workspace)
  }
  public nonisolated static func scope(_ id: String, _ name: String) -> Scope {
    let lowerID = id.lowercased()
    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowerName = cleanName.lowercased()
    let target = lowerID + " " + lowerName
    if ["cursor", "vscode", "visual studio code", "xcode", "terminal", "iterm"].contains(
      where: target.contains)
    {
      return .CODE
    }
    if [
      "wechat", "微信", "企业微信", "wecom", "wxwork", "飞书", "lark", "feishu", "slack",
      "dingtalk", "钉钉", "tencent.qq", "telegram", "discord", "whatsapp", "mobilesms",
    ].contains(where: target.contains)
      || lowerName == "qq" || lowerName == "messages" || cleanName == "信息"
    {
      return .CHAT
    }
    return .DOCS
  }
  private nonisolated static func walk(_ root: AXUIElement, excluding focus: AXUIElement?)
    -> [String]
  {
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(40))
    let end = deadline.advanced(by: .milliseconds(-5))
    var queue = [(root, 0)]
    var index = 0
    var lines = [String]()
    while index < queue.count && index < 120 && ContinuousClock.now < end {
      let (node, depth) = queue[index]
      index += 1
      if let focus, CFEqual(node, focus) { continue }
      AXUIElementSetMessagingTimeout(node, 0.002)
      guard Accessibility.safe(node), ContinuousClock.now < end else { continue }
      if let role = Accessibility.value(node, kAXRoleAttribute) as? String,
        ["AXStaticText", "AXTextArea", "AXTextField"].contains(role), ContinuousClock.now < end,
        let text = Accessibility.value(node, kAXValueAttribute) as? String, !text.isEmpty,
        text.utf16.count <= 240, !Privacy.sensitive(text)
      {
        lines.append(String(text.prefix(120)))
      }
      guard depth < 5, queue.count < 120, ContinuousClock.now < end else { continue }
      var children: CFArray?
      if AXUIElementCopyAttributeValues(
        node, kAXVisibleChildrenAttribute as CFString, 0, 120 - queue.count, &children) != .success,
        ContinuousClock.now < end
      {
        _ = AXUIElementCopyAttributeValues(
          node, kAXChildrenAttribute as CFString, 0, 120 - queue.count, &children)
      }
      if let nodes = children as? [AXUIElement] {
        queue += nodes.prefix(120 - queue.count).map { ($0, depth + 1) }
      }
    }
    return ContinuousClock.now <= deadline ? lines : []
  }
}
