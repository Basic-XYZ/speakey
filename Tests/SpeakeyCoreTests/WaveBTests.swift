import Foundation
import SQLite3
import Testing

@testable import SpeakeyCore

@Test func allVoiceRankBoundaries() {
  let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_760_000_000))
  func growth(_ chars: Int) -> VoiceProgression {
    VoiceProgression(now: day, calendar: .current, days: [day: chars])
  }
  let thresholds = [
    0, 1000, 5000, 20000, 60000, 150000, 350000, 800000, 1_800_000, 3_500_000, 6_000_000,
    10_000_000,
  ]
  #expect(VoiceProgression.ranks.map(\.minimum) == thresholds)
  for (i, threshold) in thresholds.enumerated() {
    let p = growth(threshold)
    #expect(p.level == i + 1)
    #expect(p.fraction == (i == 11 ? 1 : 0))
    if threshold > 0 {
      let prev = growth(threshold - 1)
      #expect(prev.level == i && prev.remaining == 1 && prev.fraction < 1)
    }
  }
  let maxed = growth(15_000_000)
  #expect(maxed.level == 12 && maxed.next == nil && maxed.remaining == 0)
  #expect(maxed.fraction == 1 && maxed.totalChars == 15_000_000)
}

@Test func checkInAndStreakAcrossMidnight() async throws {
  let db = try MemoryStore()
  let calendar = Calendar.current
  let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_760_000_000))
  func add(_ date: Date, _ text: String) async throws {
    var record = Record(text, text, .CHAT, seconds: 1)
    record.date = date
    try await db.commitRecord(record, hits: [])
  }
  try await add(calendar.date(byAdding: .day, value: -2, to: midnight)!, "甲")
  try await add(midnight.addingTimeInterval(-1), "乙")
  let pending = try await db.progression(now: midnight)
  #expect(pending.streakDays == 2 && pending.streakPendingToday && !pending.checkedInToday)
  try await add(midnight, "丙丁")
  try await add(midnight.addingTimeInterval(20), "戊")
  let today = try await db.progression(now: midnight.addingTimeInterval(50))
  #expect(today.todayChars == 3 && today.totalChars == 5 && today.checkedInToday)
  #expect(today.streakDays == 3 && !today.streakPendingToday)
  #expect(today.last7Days.map(\.chars) == [0, 0, 0, 0, 1, 1, 3])
  let broken = try await db.progression(now: calendar.date(byAdding: .day, value: 2, to: midnight)!)
  #expect(broken.streakDays == 0 && !broken.streakPendingToday)
}

@Test func migrateV1RecordAndFilter() async throws {
  let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let path = dir.appending(path: "memory.sqlite").path
  let id = UUID()
  var sql: OpaquePointer?
  try #require(sqlite3_open(path, &sql) == SQLITE_OK)
  let fixture = """
    CREATE TABLE records(id TEXT PRIMARY KEY NOT NULL, raw TEXT NOT NULL, pass1 TEXT NOT NULL, result TEXT NOT NULL, scope TEXT NOT NULL, bundle_id TEXT NOT NULL, latency_ms INTEGER NOT NULL, applied_fixes_json TEXT NOT NULL, created_ms INTEGER NOT NULL, seconds REAL NOT NULL);
    INSERT INTO records VALUES('\(id.uuidString)','原话','初稿','结果','CODE','com.example.Cursor',30,'[]',10000,2);
    PRAGMA user_version=1;
    """
  let result = sqlite3_exec(sql, fixture, nil, nil, nil)
  sqlite3_close(sql)
  try #require(result == SQLITE_OK)
  let db = try MemoryStore(path: path)
  #expect(try await db.pragma().first == "2")
  let r = try #require(try await db.history(appName: "Cursor").first)
  #expect(r.id == id && r.raw == "原话" && r.pass1 == "初稿" && r.result == "结果")
  #expect(r.bundleID == "com.example.Cursor" && r.appName == "Cursor")
  #expect(try await db.applicationNames() == ["Cursor"])
}

@Test func applicationsAndGrowthIgnorePaging() async throws {
  let db = try MemoryStore()
  #expect(try await db.applicationNames().isEmpty)
  #expect(try await db.terms().isEmpty)
  #expect(try await db.history().isEmpty)
  let start = try await db.progression()
  #expect(start.totalChars == 0 && start.level == 1 && !start.checkedInToday)
  for i in 0..<104 {
    var r = Record("词", "词", .CODE)
    r.appName = i < 101 ? "微信" : i == 101 ? "Test's" : i == 102 ? "Speakey" : ""
    r.date = Date(timeIntervalSince1970: Double(1000 + i))
    try await db.commitRecord(r, hits: [])
  }
  #expect(try await db.applicationNames() == ["微信", "其他应用", "Speakey", "Test's"])
  #expect(try await db.history(appName: "Test's").count == 1)
  #expect(try await db.history(appName: "' OR 1=1").isEmpty)
  #expect(try await db.history(appName: "微信", limit: 50, offset: 100).count == 1)
  #expect(try await db.progression().totalChars == 104)
}
@Test func removeBothKindsAndReopen() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let path = root.appending(path: "memory.sqlite").path
  let db = try MemoryStore(path: path)
  let term = Term("错 -> 对")!
  let pending = Term("候选", pending: true)!
  try await db.save(term)
  try await db.save(pending)
  try await db.commitRecord(Record("错", "对", .CHAT), hits: [term.id])
  try await db.remove(term.id)
  try await db.remove(pending.id)
  let reopened = try MemoryStore(path: path)
  #expect(try await reopened.terms().isEmpty)
  #expect(try await reopened.history().first?.result == "对")
  #expect(try await reopened.progression().corrections == 1)
}

@Test func streakExtendsPastChartAndDST() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
  let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10)))
  var days = [Date: Int]()
  for offset in -11...0 {
    days[try #require(calendar.date(byAdding: .day, value: offset, to: now))] = 100
  }
  let growth = VoiceProgression(
    now: now, calendar: calendar, days: days, todaySeconds: 15, totalSeconds: 180)
  #expect(growth.streakDays == 12 && growth.last7Days.count == 7)
  #expect(growth.level == 2 && growth.totalChars == 1200)
  #expect(growth.speedRatio == 2 && growth.savedMinutes == 3)
}
