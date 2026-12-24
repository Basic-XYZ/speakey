import Foundation
import Testing

@testable import SpeakeyCore

@Test func manualSpecialWord() throws {
  #expect(Term.manualEntries(correct: " \n ", wrong: "拼写").isEmpty)
  for wrong in ["", "  ,，、\n swiftUI "] {
    let entries = Term.manualEntries(correct: " SwiftUI\n", wrong: wrong)
    let word = try #require(entries.first)
    #expect(entries.count == 1 && word.source == nil && word.word == "SwiftUI")
    #expect(word.scope == .ALL && word.origin == .manual && !word.pending)
  }
}

@Test func manualAliasesPreserveOrder() {
  let created = Date(timeIntervalSince1970: 123)
  let entries = Term.manualEntries(
    correct: " SwiftUI ", wrong: " 思微夫特, , SWIFT ux，swift UX、SWIFTUI\r\n思威夫特、思微夫特\n 斯威夫特 ",
    scope: .CODE, created: created)
  #expect(entries.map(\.source) == ["思微夫特", "SWIFT ux", "思威夫特", "斯威夫特"])
  #expect(
    entries.allSatisfy {
      $0.word == "SwiftUI" && $0.scope == .CODE && $0.created == created && !$0.pending
        && $0.origin == .manual
    })
}

@Test func manualBatchAndCorrection() async throws {
  let db = try MemoryStore()
  let existing = Term("Old -> 保留", hits: 9)!
  try await db.save(existing)
  let batch = Term.manualEntries(correct: "SwiftUI", wrong: "思微夫特,old,思威夫特")
  let first = try await db.saveManual(batch)
  #expect(first.added == 2 && first.skipped == 1)
  let again = try await db.saveManual(batch)
  #expect(again.added == 0 && again.skipped == 3)
  let terms = try await db.terms()
  #expect(
    terms.count == 3 && terms.contains { $0.id == existing.id && $0.hits == 9 && $0.word == "保留" })
  #expect(Pass1(terms, scope: .CODE).apply("思微夫特和思威夫特").text == "SwiftUI和SwiftUI")
  #expect(HotwordBuilder(terms, scope: .CHAT).build([]).filter { $0 == "SwiftUI" }.count == 1)
  let scoped = try await db.saveManual(Term.manualEntries(correct: "old", wrong: "", scope: .CHAT))
  #expect(scoped.added == 1 && scoped.skipped == 0)
}

@Test func manualBatchRollsBackUnexpectedConflict() async throws {
  let db = try MemoryStore()
  var batch = Term.manualEntries(correct: "快语", wrong: "快鱼、快雨")
  batch[1].id = batch[0].id
  await #expect(throws: MemoryError.self) { try await db.saveManual(batch) }
  #expect(try await db.terms().isEmpty)
}

@Test func structuredTermsKeepLiteralArrows() async throws {
  let db = try MemoryStore()
  let entries = Term.manualEntries(correct: "a -> b → c", wrong: "")
  #expect(try await db.saveManual(entries).added == 1)
  #expect(try await db.terms().first?.word == "a -> b → c")
}
