import Foundation

public enum Scope: String, Codable, CaseIterable, Sendable { case ALL, CODE, CHAT, DOCS }
public enum Order: String, CaseIterable {
  case hot = "最热排行"
  case latest = "最新添加"
  case pending = "待确认候选"
  public func sorted(_ list: [Term]) -> [Term] {
    list.filter { $0.pending == (self == .pending) }.sorted {
      if self == .hot && $0.hits != $1.hits { return $0.hits > $1.hits }
      return $0.created > $1.created
    }
  }
}
public enum Origin: String, Codable, Sendable { case manual, auto_diff }
public struct AppliedFix: Codable, Sendable, Equatable {
  public let id: UUID, source: String, word: String
}
public struct Term: Identifiable, Codable, Sendable {
  public var id = UUID(), source: String?, word: String, scope: Scope, hits: Int, created: Date,
    pending: Bool
  public var origin: Origin = .manual
  public var lastHit: Date?
  public func weight(at now: Date) -> Double {
    Double(hits + 1) * exp2(-max(0, now.timeIntervalSince(lastHit ?? created)) / 2_592_000)
  }
  public var label: String { (source.map { $0 + " → " } ?? "") + word }
  public init?(
    _ input: String, _ scope: Scope = .ALL, hits: Int = 0, created: Date = Date(),
    pending: Bool = false
  ) {
    let parts = input.replacingOccurrences(of: "→", with: "->").components(separatedBy: "->").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard parts.count <= 2, !parts.contains(""), let last = parts.last else { return nil }
    self.init(
      source: parts.count == 2 ? parts.first : nil, word: last, scope: scope, hits: hits,
      created: created, pending: pending)
  }

  public static func manualEntries(
    correct: String, wrong: String, scope: Scope = .ALL, created: Date = Date()
  ) -> [Term] {
    let word = correct.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty else { return [] }
    var seen: Set<String> = [word.lowercased()]
    var entries = [Term]()
    for part in wrong.split(whereSeparator: { $0.isNewline || ",，、".contains($0) }) {
      let source = part.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !source.isEmpty, seen.insert(source.lowercased()).inserted else { continue }
      entries.append(Term(source: source, word: word, scope: scope, created: created))
    }
    if entries.isEmpty {
      entries.append(Term(source: nil, word: word, scope: scope, created: created))
    }
    return entries
  }

  init(
    source: String?, word: String, scope: Scope, hits: Int = 0, created: Date, pending: Bool = false
  ) {
    self.source = source
    self.word = word
    self.scope = scope
    self.hits = hits
    self.created = created
    self.pending = pending
  }
}
public struct Record: Identifiable, Codable, Sendable {
  public var id = UUID(), date = Date(), raw: String, result: String, scope: Scope, seconds: Double
  public var appName = ""
  public var pendingAudio = false
  static func applicationName(_ name: String, bundleID: String) -> String {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !clean.isEmpty { return clean }
    let suffix =
      bundleID.components(separatedBy: ".").last?.trimmingCharacters(in: .whitespacesAndNewlines)
      ?? ""
    return suffix.isEmpty ? "其他应用" : suffix
  }
  public var pass1: String, bundleID = "", latencyMS = 0, fixes = [AppliedFix]()
  public init(
    _ raw: String, _ result: String, _ scope: Scope, seconds: Double = 0,
    pendingAudio: Bool = false
  ) {
    self.raw = raw
    pass1 = raw
    self.result = result
    self.scope = scope
    self.seconds = seconds
    self.pendingAudio = pendingAudio
  }
}
public struct StyleProfile: Codable, Sendable {
  public var scope: Scope, apps: String, instruction: String
  public var omitTrailingPeriod = false, preserveCodeTokens = false, deepContextEnabled = false
  public static let defaults = [
    Self(
      scope: .CODE, apps: "Cursor / Xcode", instruction: "保留标识符与英文大小写", preserveCodeTokens: true),
    Self(scope: .CHAT, apps: "微信 / 飞书", instruction: "自然口语，简洁直接", omitTrailingPeriod: true),
    Self(scope: .DOCS, apps: "Notion / 邮件", instruction: "清晰分句，规范标点"),
  ]
}
public struct Statistics: Sendable {
  public var daily: [Int], corrections: Int, wpm: Int
  public init(_ records: [Record], now: Date = Date()) {
    let calendar = Calendar.current
    daily = (0...6).reversed().map { offset in
      let day = calendar.date(byAdding: .day, value: -offset, to: now)!
      return records.filter { calendar.isDate($0.date, inSameDayAs: day) }.reduce(0) {
        $0 + $1.result.count
      }
    }
    corrections = records.filter { $0.raw != $0.result }.count
    let duration = records.reduce(0) { $0 + $1.seconds }
    wpm = duration > 0 ? Int(Double(records.reduce(0) { $0 + $1.result.count }) * 12 / duration) : 0
  }
}
