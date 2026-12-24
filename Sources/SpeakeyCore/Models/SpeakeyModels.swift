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
public struct Term: Identifiable, Codable, Sendable {
  public var id = UUID(), source: String?, word: String, scope: Scope, hits: Int, created: Date,
    pending: Bool
  public var label: String { (source.map { $0 + " → " } ?? "") + word }
  public init?(
    _ input: String, _ scope: Scope = .ALL, hits: Int = 0, created: Date = Date(),
    pending: Bool = false
  ) {
    let parts = input.replacingOccurrences(of: "→", with: "->").components(separatedBy: "->").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard parts.count <= 2, !parts.contains(""), let last = parts.last else { return nil }
    source = parts.count == 2 ? parts.first : nil
    word = last
    self.scope = scope
    self.hits = hits
    self.created = created
    self.pending = pending
  }
}
public struct Record: Identifiable, Codable, Sendable {
  public var id = UUID(), date = Date(), raw: String, result: String, scope: Scope, seconds: Double
  public init(_ raw: String, _ result: String, _ scope: Scope, seconds: Double = 0) {
    self.raw = raw
    self.result = result
    self.scope = scope
    self.seconds = seconds
  }
}
public struct StyleProfile: Codable, Sendable {
  public var scope: Scope, apps: String, instruction: String
  public static let defaults = [
    Self(scope: .CODE, apps: "Cursor / Xcode", instruction: "保留标识符与英文大小写"),
    Self(scope: .CHAT, apps: "微信 / 飞书", instruction: "自然口语，简洁直接"),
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
public protocol MemoryStore: Sendable {
  func terms(for scope: Scope) async throws -> [Term]
  func save(_ term: Term) async throws
  func commit(_ record: Record, hits: Set<UUID>) async throws
  func history(query: String, scope: Scope) async throws -> [Record]
}
