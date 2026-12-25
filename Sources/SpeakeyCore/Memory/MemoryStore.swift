import Foundation
import SQLite3

extension Date {
  fileprivate var ms: String { String(Int64((timeIntervalSince1970 * 1000).rounded())) }
  fileprivate init(ms: String) { self.init(timeIntervalSince1970: (Double(ms) ?? 0) / 1000) }
}
extension Bool { fileprivate var bit: String { self ? "1" : "0" } }
public enum MemoryError: Error, LocalizedError {
  case sqlite(Int32)
  case invalid, version
  public var errorDescription: String? {
    switch self {
    case .sqlite(SQLITE_CONSTRAINT): "词条已存在或数据违反约束"
    case .sqlite(let code): "记忆库读写失败（\(code)）"
    case .invalid: "记忆库内容无效"
    case .version: "记忆库版本高于当前应用"
    }
  }
}
// Owned exclusively by MemoryStore. Statements never escape the actor.
private final class Database {
  let db: OpaquePointer
  init(_ path: String) throws {
    var handle: OpaquePointer?
    let rc = sqlite3_open(path, &handle)
    guard rc == SQLITE_OK, let handle else {
      sqlite3_close(handle)
      throw MemoryError.sqlite(rc)
    }
    db = handle
    sqlite3_busy_timeout(db, 2000)
    try run("PRAGMA journal_mode=WAL")
    try run("PRAGMA foreign_keys=ON")
    try transaction {
      let version = try run("PRAGMA user_version")[0][0]
      guard ["0", "1", "2", "3"].contains(version) else { throw MemoryError.version }
      if version == "0" {
        for statement in Self.v1 { try run(statement) }
        for style in StyleProfile.defaults { try save(style) }
        try run("PRAGMA user_version=1")
      }
      if version == "0" || version == "1" {
        try run("ALTER TABLE records ADD COLUMN app_name TEXT NOT NULL DEFAULT ''")
        for row in try run("SELECT DISTINCT bundle_id FROM records") {
          try run(
            "UPDATE records SET app_name=? WHERE bundle_id=?",
            [Record.applicationName("", bundleID: row[0]), row[0]])
        }
        try run("CREATE INDEX by_application ON records(app_name,created_ms DESC)")
        try run("PRAGMA user_version=2")
      }
      if version != "3" {
        try run("ALTER TABLE records ADD COLUMN pending_audio INTEGER NOT NULL DEFAULT 0")
        try run("CREATE INDEX by_pending_audio ON records(pending_audio,created_ms DESC)")
        try run("PRAGMA user_version=3")
      }
    }
  }
  deinit { sqlite3_close(db) }
  @discardableResult func run(_ sql: String, _ args: [String?] = []) throws -> [[String]] {
    var stmt: OpaquePointer?
    let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
    guard rc == SQLITE_OK, let stmt else { throw MemoryError.sqlite(rc) }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_bind_parameter_count(stmt) == args.count else { throw MemoryError.invalid }
    for (offset, value) in args.enumerated() {
      let i = Int32(offset + 1)
      let code =
        value.map {
          sqlite3_bind_text(
            stmt, i, $0, Int32($0.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        } ?? sqlite3_bind_null(stmt, i)
      guard code == SQLITE_OK else { throw MemoryError.sqlite(code) }
    }
    var rows = [[String]]()
    while true {
      let code = sqlite3_step(stmt)
      if code == SQLITE_DONE { return rows }
      guard code == SQLITE_ROW else { throw MemoryError.sqlite(code) }
      rows.append(
        (0..<sqlite3_column_count(stmt)).map { i in
          guard let ptr = sqlite3_column_text(stmt, i) else { return "" }
          return String(
            decoding: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, i))),
            as: UTF8.self)
        })
    }
  }
  func transaction<T>(_ block: () throws -> T) throws -> T {
    try run("BEGIN IMMEDIATE")
    do {
      let result = try block()
      try run("COMMIT")
      return result
    } catch {
      try run("ROLLBACK")
      throw error
    }
  }
  func save(_ style: StyleProfile) throws {
    try run(
      "INSERT OR REPLACE INTO styles VALUES(?,?,?,?,?,?)",
      [
        style.scope.rawValue, style.apps, style.instruction, style.omitTrailingPeriod.bit,
        style.preserveCodeTokens.bit, style.deepContextEnabled.bit,
      ])
  }
  static let v1 = [
    """
    CREATE TABLE terms(id TEXT PRIMARY KEY NOT NULL,source TEXT,word TEXT NOT NULL,norm_pinyin TEXT NOT NULL,fuzzy_pinyin TEXT NOT NULL,
    scope TEXT NOT NULL,origin TEXT NOT NULL CHECK(origin IN ('manual','auto_diff')),pending INTEGER NOT NULL,hits INTEGER NOT NULL CHECK(hits>=0),
    created_ms INTEGER NOT NULL,last_hit_ms INTEGER NOT NULL)
    """,
    "CREATE UNIQUE INDEX term_key ON terms(scope,lower(coalesce(source,word)))",
    "CREATE INDEX hot ON terms(pending,hits DESC,created_ms DESC)",
    "CREATE INDEX recent ON terms(pending,created_ms DESC)",
    "CREATE INDEX sounds ON terms(scope,fuzzy_pinyin)",
    """
    CREATE TABLE records(id TEXT PRIMARY KEY NOT NULL,raw TEXT NOT NULL,pass1 TEXT NOT NULL,result TEXT NOT NULL,scope TEXT NOT NULL,bundle_id TEXT NOT NULL,
    latency_ms INTEGER NOT NULL,applied_fixes_json TEXT NOT NULL,created_ms INTEGER NOT NULL,seconds REAL NOT NULL)
    """,
    "CREATE INDEX timeline ON records(scope,created_ms DESC)",
    "CREATE INDEX by_date ON records(created_ms DESC)",
    "CREATE TABLE record_hits(record_id TEXT NOT NULL REFERENCES records(id) ON DELETE CASCADE,term_id TEXT NOT NULL REFERENCES terms(id) ON DELETE CASCADE,PRIMARY KEY(record_id,term_id))",
    "CREATE TABLE styles(scope TEXT PRIMARY KEY NOT NULL,app_names TEXT NOT NULL,instruction TEXT NOT NULL,omit_trailing_period INTEGER NOT NULL,preserve_code_tokens INTEGER NOT NULL,deep_context_enabled INTEGER NOT NULL)",
  ]
}

public struct SaveBatchResult: Sendable, Equatable {
  public let added: Int, skipped: Int
}

public actor MemoryStore {
  private let db: Database
  public init(path: String = ":memory:") throws { db = try Database(path) }
  public static func open() async throws -> MemoryStore {
    let folder = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    ).appending(path: "Speakey")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return try MemoryStore(path: folder.appending(path: "memory.sqlite").path)
  }
  func pragma() throws -> [String] {
    try ["user_version", "foreign_keys", "journal_mode"].map { try db.run("PRAGMA " + $0)[0][0] }
  }
  private func decode(_ row: [String]) throws -> Term {
    guard let scope = Scope(rawValue: row[5]), let id = UUID(uuidString: row[0]),
      let origin = Origin(rawValue: row[6]), let hits = Int(row[8]),
      !row[2].isEmpty
    else { throw MemoryError.invalid }
    var term = Term(
      source: row[1].isEmpty ? nil : row[1], word: row[2], scope: scope, hits: hits,
      created: Date(ms: row[9]), pending: row[7] == "1")
    term.id = id
    term.origin = origin
    term.lastHit = row[10] == "0" ? nil : Date(ms: row[10])
    return term
  }
  public func terms(for scope: Scope = .ALL, order: Order? = nil) throws -> [Term] {
    let all = try db.run(
      "SELECT * FROM terms WHERE ?='ALL' OR scope IN ('ALL',?) ORDER BY created_ms DESC,rowid DESC",
      [scope.rawValue, scope.rawValue]
    ).map(decode)
    return order?.sorted(all) ?? all
  }
  private func termValues(_ t: Term) -> [String?] {
    let sound = PhoneticIndexer(t.source ?? t.word)
    return [
      t.id.uuidString, t.source, t.word, sound.normal, sound.fuzzy, t.scope.rawValue,
      t.origin.rawValue, t.pending.bit, String(t.hits), t.created.ms, t.lastHit?.ms ?? "0",
    ]
  }

  public func saveManual(_ terms: [Term]) throws -> SaveBatchResult {
    try db.transaction {
      var added = 0
      for term in terms {
        guard term.origin == .manual, !term.pending, !term.word.isEmpty else {
          throw MemoryError.invalid
        }
        try db.run(
          """
          INSERT INTO terms VALUES(?,?,?,?,?,?,?,?,?,?,?)
          ON CONFLICT(scope,lower(coalesce(source,word))) DO NOTHING
          """, termValues(term))
        added += Int(sqlite3_changes(db.db))
      }
      return SaveBatchResult(added: added, skipped: terms.count - added)
    }
  }

  public func save(_ t: Term) throws {
    try db.run(
      """
      INSERT INTO terms VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
      source=excluded.source,word=excluded.word,norm_pinyin=excluded.norm_pinyin,fuzzy_pinyin=excluded.fuzzy_pinyin,scope=excluded.scope,pending=excluded.pending
      """, termValues(t))
  }
  public func confirm(_ id: UUID) throws {
    try db.run("UPDATE terms SET pending=0 WHERE id=?", [id.uuidString])
  }
  public func remove(_ id: UUID) throws {
    try db.run("DELETE FROM terms WHERE id=?", [id.uuidString])
  }
  public func observe(_ candidate: Term, autoConfirm: Bool = false) throws -> Term? {
    guard let source = candidate.source else { throw MemoryError.invalid }
    return try db.transaction {
      if let row = try db.run(
        "SELECT * FROM terms WHERE scope=? AND lower(coalesce(source,word))=lower(?)",
        [candidate.scope.rawValue, source]
      ).first {
        var existing = try decode(row)
        if autoConfirm {
          guard existing.origin == .auto_diff else { return nil }
          if existing.pending || existing.word != candidate.word {
            try db.run(
              "UPDATE terms SET word=?, pending=0 WHERE id=?",
              [candidate.word, existing.id.uuidString])
            existing.word = candidate.word
            existing.pending = false
            return existing
          }
          return nil
        }
        guard existing.pending, existing.origin == .auto_diff, existing.word == candidate.word
        else { return nil }
        try confirm(existing.id)
        existing.pending = false
        return existing
      }
      var new = candidate
      new.pending = !autoConfirm
      new.origin = .auto_diff
      try save(new)
      return new
    }
  }
  public func commitRecord(_ r: Record, hits: Set<UUID>) throws {
    let fixes = String(decoding: try JSONEncoder().encode(r.fixes), as: UTF8.self)
    try db.transaction {
      try db.run(
        "INSERT INTO records VALUES(?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING",
        [
          r.id.uuidString, r.raw, r.pass1, r.result, r.scope.rawValue, r.bundleID,
          String(r.latencyMS), fixes, r.date.ms, String(r.seconds),
          Record.applicationName(r.appName, bundleID: r.bundleID), r.pendingAudio.bit,
        ])
      guard sqlite3_changes(db.db) == 1 else { return }
      for id in hits {
        try db.run("INSERT INTO record_hits VALUES(?,?)", [r.id.uuidString, id.uuidString])
        try db.run(
          "UPDATE terms SET hits=hits+1,last_hit_ms=max(last_hit_ms,CAST(? AS INTEGER)) WHERE id=?",
          [r.date.ms, id.uuidString])
      }
    }
  }
  public func updateResult(_ id: UUID, _ result: String) throws {
    try db.run("UPDATE records SET result=? WHERE id=?", [result, id.uuidString])
  }
  public func updateTranscript(
    _ id: UUID, raw: String, pass1: String, result: String, fixes: [AppliedFix],
    hits: Set<UUID> = [], pendingAudio: Bool = false
  ) throws {
    let encodedFixes = String(decoding: try JSONEncoder().encode(fixes), as: UTF8.self)
    let nowMS = Date().ms
    try db.transaction {
      try db.run(
        "UPDATE records SET raw=?,pass1=?,result=?,applied_fixes_json=?,pending_audio=? WHERE id=?",
        [raw, pass1, result, encodedFixes, pendingAudio.bit, id.uuidString])
      for termID in hits {
        try db.run(
          "INSERT OR IGNORE INTO record_hits VALUES(?,?)", [id.uuidString, termID.uuidString])
        if sqlite3_changes(db.db) == 1 {
          try db.run(
            "UPDATE terms SET hits=hits+1,last_hit_ms=max(last_hit_ms,CAST(? AS INTEGER)) WHERE id=?",
            [nowMS, termID.uuidString])
        }
      }
    }
  }
  public func pendingAudioRecords(limit: Int = 20) throws -> [Record] {
    try db.run(
      "SELECT * FROM records WHERE pending_audio=1 ORDER BY created_ms DESC,rowid DESC LIMIT ?",
      [String(max(0, limit))]
    ).map(decodeRecord)
  }
  /// Returns up to `limit` fresh non-pending outputs from the SAME app within `maxAgeSeconds` (default 120s),
  /// ordered oldest-to-newest for Seed-ASR `dialog_ctx` and LLM `<recent_context>` continuity.
  public func recentOutputs(
    bundleID: String, maxAgeSeconds: TimeInterval = 120, limit: Int = 2, now: Date = Date()
  ) throws -> [String] {
    let cleanBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanBundle.isEmpty, limit > 0 else { return [] }
    let cutoff = now.addingTimeInterval(-maxAgeSeconds)
    let rows = try db.run(
      """
      SELECT result FROM records
      WHERE pending_audio=0 AND lower(bundle_id)=lower(?) AND created_ms>=?
      ORDER BY created_ms DESC,rowid DESC LIMIT ?
      """,
      [cleanBundle, cutoff.ms, String(limit)])
    return rows.map { $0[0].trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .reversed()
  }
  public func statistics(now: Date = Date()) throws -> Statistics {
    let calendar = Calendar.current
    let start = calendar.startOfDay(for: now)
    var result = Statistics([], now: now)
    var seconds = 0.0
    for index in 0..<7 {
      guard let day = calendar.date(byAdding: .day, value: index - 6, to: start),
        let next = calendar.date(byAdding: .day, value: 1, to: day)
      else { throw MemoryError.invalid }
      let row = try db.run(
        "SELECT coalesce(sum(length(result)),0),coalesce(sum(raw<>result),0),coalesce(sum(seconds),0) FROM records WHERE pending_audio=0 AND created_ms>=? AND created_ms<?",
        [day.ms, next.ms])[0]
      result.daily[index] = Int(row[0]) ?? 0
      result.corrections += Int(row[1]) ?? 0
      seconds += Double(row[2]) ?? 0
    }
    result.wpm = seconds > 0 ? Int(Double(result.daily.reduce(0, +)) * 12 / seconds) : 0
    return result
  }
  public func applicationNames() throws -> [String] {
    try db.run(
      "SELECT app_name FROM records GROUP BY app_name ORDER BY count(*) DESC,max(created_ms) DESC,app_name"
    ).map { $0[0] }
  }

  public func progression(now: Date = Date()) throws -> VoiceProgression {
    let calendar = Calendar.current
    var days = [Date: Int]()
    var seconds = 0.0
    var todaySeconds = 0.0
    var corrections = 0
    let rows = try db.run(
      """
      SELECT min(created_ms),sum(length(result)),sum(seconds),sum(raw<>result)
      FROM records WHERE pending_audio=0 GROUP BY date(created_ms/1000.0,'unixepoch','localtime')
      """)
    for row in rows {
      guard let chars = Int(row[1]), let duration = Double(row[2]), let changes = Int(row[3]) else {
        throw MemoryError.invalid
      }
      let day = calendar.startOfDay(for: Date(ms: row[0]))
      days[day, default: 0] += chars
      if calendar.isDate(day, inSameDayAs: now) { todaySeconds += duration }
      seconds += duration
      corrections += changes
    }
    return VoiceProgression(
      now: now, calendar: calendar, days: days,
      todaySeconds: todaySeconds, totalSeconds: seconds, corrections: corrections)
  }

  private func decodeRecord(_ row: [String]) throws -> Record {
    guard row.count >= 11, let id = UUID(uuidString: row[0]), let scope = Scope(rawValue: row[4]),
      let seconds = Double(row[9]), let latency = Int(row[6])
    else { throw MemoryError.invalid }
    var record = Record(
      row[1], row[3], scope, seconds: seconds,
      pendingAudio: row.count >= 12 && row[11] == "1")
    record.pass1 = row[2]
    record.id = id
    record.bundleID = row[5]
    record.appName = row[10]
    record.latencyMS = latency
    record.date = Date(ms: row[8])
    record.fixes = try JSONDecoder().decode([AppliedFix].self, from: Data(row[7].utf8))
    return record
  }

  public func history(
    query: String = "", scope: Scope = .ALL, appName: String? = nil, corrected: Bool = false,
    limit: Int = 50,
    offset: Int = 0
  ) throws -> [Record] {
    var clauses = [String]()
    var args = [String]()
    if scope != .ALL {
      clauses.append("scope=?")
      args.append(scope.rawValue)
    }
    if let appName {
      clauses.append("app_name=?")
      args.append(appName)
    }
    if corrected { clauses.append("raw<>result") }
    if !query.isEmpty {
      clauses.append("(instr(lower(raw),lower(?)) OR instr(lower(result),lower(?)))")
      args += [query, query]
    }
    let filter = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
    return try db.run(
      "SELECT * FROM records" + filter + " ORDER BY created_ms DESC,rowid DESC LIMIT ? OFFSET ?",
      args + [String(max(0, limit)), String(max(0, offset))]
    ).map(decodeRecord)
  }
  public func save(_ style: StyleProfile) throws { try db.save(style) }
  public func styles() throws -> [StyleProfile] {
    try db.run(
      "SELECT * FROM styles ORDER BY CASE scope WHEN 'CODE' THEN 0 WHEN 'CHAT' THEN 1 ELSE 2 END"
    ).map { row in
      guard let scope = Scope(rawValue: row[0]) else { throw MemoryError.invalid }
      return StyleProfile(
        scope: scope, apps: row[1], instruction: row[2], omitTrailingPeriod: row[3] == "1",
        preserveCodeTokens: row[4] == "1", deepContextEnabled: row[5] == "1")
    }
  }
}
