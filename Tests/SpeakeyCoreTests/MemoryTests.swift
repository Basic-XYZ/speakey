import Foundation
import Testing

@testable import SpeakeyCore

@Test func migrateAndReopen() async throws {
  let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let path = dir.appending(path: "memory.sqlite").path
  let first = try MemoryStore(path: path)
  #expect(try await first.pragma() == ["2", "1", "wal"])
  #expect(try await first.terms().isEmpty)
  var styles = try await first.styles()
  #expect(styles.count == 3)
  styles[0].instruction = "test"
  styles[0].deepContextEnabled = true
  try await first.save(styles[0])
  try await first.save(Term("Speakey")!)
  let second = try MemoryStore(path: path)
  #expect(try await second.terms().first?.word == "Speakey")
  #expect(try await second.styles().first?.instruction == "test")
  #expect(try await second.styles().first?.deepContextEnabled == true)
}
@Test func rollbackForeignKey() async throws {
  let db = try MemoryStore()
  let term = Term("语言")!
  try await db.save(term)
  await #expect(throws: MemoryError.self) {
    try await db.commitRecord(Record("a", "b", .CODE), hits: [term.id, UUID()])
  }
  #expect(try await db.history().isEmpty)
  #expect(try await db.terms().first?.hits == 0)
}
@Test func idempotentCommit() async throws {
  let db = try MemoryStore()
  let term = Term("快鱼 -> 快语")!
  try await db.save(term)
  let pass = Pass1([term], scope: .CHAT).apply("快鱼")
  var r = Record("快鱼", pass.text, .CHAT)
  r.fixes = pass.fixes
  r.pass1 = pass.text
  r.bundleID = "example"
  try await db.commitRecord(r, hits: pass.hits)
  try await db.commitRecord(r, hits: [UUID()])
  #expect(try await db.terms().first?.hits == 1)
  #expect(try await db.terms().first?.lastHit != nil)
  #expect(try await db.history().first?.fixes == pass.fixes)
  #expect(try await db.history().count == 1)
  try await db.updateResult(r.id, "快语。")
  #expect(try await db.history().first?.result == "快语。")
}
@Test func boundSearchAndPaging() async throws {
  let db = try MemoryStore()
  for i in 0..<4 {
    var r = Record("A_%'\(i)", i == 1 ? "A_%'1" : "B", i == 2 ? .CHAT : .CODE)
    r.date = Date(timeIntervalSince1970: Double(i))
    try await db.commitRecord(r, hits: [])
  }
  #expect(try await db.history(query: "%'", scope: .CODE, corrected: true).count == 2)
  #expect(try await db.history(query: "' OR 1=1").isEmpty)
  #expect(try await db.history(limit: 1, offset: 1).first?.scope == .CHAT)
}
@Test func termViewsAndUniqueness() async throws {
  let db = try MemoryStore()
  for term in [
    Term("A", hits: 30, created: Date(timeIntervalSince1970: 1))!, Term("B")!,
    Term("C", pending: true)!,
  ] { try await db.save(term) }
  #expect(try await db.terms(order: .hot).first?.word == "A")
  #expect(try await db.terms(order: .latest).first?.word == "B")
  #expect(try await db.terms(order: .pending).map(\.word) == ["C"])
  await #expect(throws: MemoryError.self) { try await db.save(Term("a -> thing")!) }
}
@Test func repeatedCandidateAndUndo() async throws {
  let db = try MemoryStore()
  let candidate = try #require(
    PassiveLearner.candidate("打开 SwfitUI 窗口", "打开 SwiftUI 窗口", scope: .CODE))
  #expect(candidate.label == "SwfitUI → SwiftUI")
  let first = try #require(try await db.observe(candidate))
  #expect(first.pending && first.origin == .auto_diff)
  let second = try #require(try await db.observe(candidate))
  #expect(!second.pending && first.id == second.id)
  try await db.remove(first.id)
  #expect(try await db.terms().isEmpty)
  try await db.save(candidate)
  try await db.confirm(candidate.id)
  #expect(try await db.terms().first?.pending == false)
}
@Test func sevenDayTotalsIgnorePaging() async throws {
  let db = try MemoryStore()
  let now = Date()
  for i in 0..<102 {
    var r = Record("A", "AB", .DOCS, seconds: 1)
    r.date = i == 101 ? now.addingTimeInterval(-86400 * 10) : now
    try await db.commitRecord(r, hits: [])
  }
  let stats = try await db.statistics(now: now)
  #expect(stats.daily.last == 202)
  #expect(stats.corrections == 101)
  #expect(stats.wpm == 24)
}
