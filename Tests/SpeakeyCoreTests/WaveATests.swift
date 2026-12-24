import Foundation
import Testing

@testable import SpeakeyCore

@Test func polishOverridesAndFormatting() throws {
  var prefs = Preferences()
  #expect(prefs.polishPrompt == PolishStyle.defaultPrompt)
  prefs.customPolishPrompt = "用短句"
  let prompt = CorrectionRequest.systemPrompt(prefs.customPolishPrompt)
  #expect(prompt.contains("用短句") && !prompt.contains("格式塔"))
  #expect(prompt.contains(CorrectionRequest.instruction))
  prefs.customPolishPrompt = " \n"
  #expect(prefs.polishPrompt == PolishStyle.defaultPrompt)
  prefs.customPolishPrompt = nil
  #expect(
    CorrectionRequest.systemPrompt(prefs.customPolishPrompt).contains(PolishStyle.defaultPrompt))
  let list = "- 甲\n\n- 乙"
  #expect(FaithfulnessGuard.checked(list, against: "甲乙") == list)
  #expect(FaithfulnessGuard.checked("- 甲3\n- 乙", against: "甲2乙") == "甲2乙")
  #expect(FaithfulnessGuard.checked("- 好的，已完成", against: "请完成这项工作") == "请完成这项工作")
}

@Test func providerMigrationAndActivation() throws {
  var prefs = Preferences()
  let obsolete = "LM Studio"
  prefs.models.append(.init(obsolete, "http://localhost", "test"))
  prefs.main = obsolete
  prefs.backup = obsolete
  prefs = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
  #expect(prefs.models.count == 10 && !prefs.models.contains { $0.id == obsolete })
  #expect(prefs.main.isEmpty && prefs.backup.isEmpty)
  let a = prefs.models[0]
  let b = prefs.models[2]
  #expect(prefs.status(a.id, configured: false) == .missing)
  prefs.saved(a, configured: false)
  #expect(!prefs.polishing)
  prefs.saved(a, configured: true)
  #expect(prefs.polishing && prefs.status(a.id, configured: true) == .active)
  prefs.saved(b, configured: true)
  #expect(prefs.status(b.id, configured: true) == .configured)
  prefs.backup = b.id
  #expect(prefs.status(b.id, configured: true) == .backup)
  prefs.selectMain(b.id)
  #expect(prefs.backup.isEmpty)
  prefs.polishEnabled = false
  prefs.saved(a, configured: true)
  #expect(!prefs.polishing && prefs.main == b.id)
}

@Test func offlineCatalogueStartsEmpty() async throws {
  #expect(OfflineModelID.allCases.count == 4)
  for id in OfflineModelID.allCases {
    let manager = OfflineModelManager(id: id)
    #expect(await manager.state == .absent)
    #expect(await manager.installed == nil)
    #expect(id.files.allSatisfy { $0.size > 0 && $0.digest.count == 64 })
    #expect(id.source.hasPrefix("https://") && id.bytes > 200_000_000)
  }
}

@Test func recordingCleanupPreservesMemory() async throws {
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let archive = AudioArchiveStore(root: root)
  let db = try MemoryStore()
  let term = Term("快语")!
  try await db.save(term)
  let r = Record("快鱼", "快语", .CHAT, seconds: 2)
  try await db.commitRecord(r, hits: [term.id])
  let growth = try await db.progression(now: r.date)
  let before = try await db.statistics(now: r.date)
  try await archive.save(Data([1, 2]), id: r.id)
  let url = root.appending(path: r.id.uuidString + ".wav")
  let wav = try Data(contentsOf: url)
  #expect(wav.count == 46 && wav.prefix(4) == Data("RIFF".utf8) && wav.suffix(2) == Data([1, 2]))
  try FileManager.default.setAttributes(
    [.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: url.path)
  try await archive.save(Data([3, 4]), id: UUID())
  let other = root.appending(path: "other.wav")
  try Data().write(to: other)
  #expect(try await archive.usage().count == 2)
  #expect(try await archive.clear(before: Date().addingTimeInterval(-604800)).bytes == 46)
  #expect(!FileManager.default.fileExists(atPath: url.path))
  #expect(try await archive.clear().count == 1)
  #expect(try await archive.usage().count == 0)
  #expect(FileManager.default.fileExists(atPath: other.path))
  let after = try await db.statistics(now: r.date)
  let retained = try await db.progression(now: r.date)
  #expect(
    retained.totalChars == growth.totalChars && retained.streakDays == 1 && retained.todayChars == 2
  )
  #expect(
    after.daily == before.daily && after.wpm == before.wpm
      && after.corrections == before.corrections)
  #expect(try await db.history().first?.result == r.result)
  #expect(try await db.terms().first?.hits == 1)
}

private struct TestRecognition: ASRProvider {
  let disconnected: Bool
  func transcribe(_ audio: AudioStream) async throws -> String {
    if disconnected { throw URLError(.networkConnectionLost) }
    var data = Data()
    for try await chunk in audio { data.append(chunk) }
    return String(data.count)
  }
}
@Test func archiveSharesRouterBuffer() async throws {
  for fail in [true, false] {
    let router = ASRRouter(
      TestRecognition(disconnected: fail), automatic: fail,
      local: TestRecognition(disconnected: false))
    let result = try await router.recognize(
      AudioStream { sink in
        sink.yield(Data([1, 2]))
        sink.yield(Data([3, 4]))
        sink.finish()
      }, retainPCM: true)
    #expect(result.text == "4" && result.pcm == Data([1, 2, 3, 4]))
  }
}

private final class PlayerStub: PlaybackDevice {
  var status: PlaybackStatus = .playing(42)
  var accepts = true
  var calls = [Bool]()
  func current() -> PlaybackStatus { status }
  func command(play: Bool, pid: pid_t) -> Bool {
    calls.append(play)
    if accepts { status = play ? .playing(pid) : .paused(pid) }
    return accepts
  }
}
@Test func mediaPauseResumeOnce() {
  let device = PlayerStub()
  let media = MediaPlaybackController(device: device)
  #expect(media.begin() == .paused)
  #expect(media.pausedBySpeakey)
  media.end()
  media.end()
  #expect(device.calls == [false, true] && !media.pausedBySpeakey)
}
@Test func mediaNeverStartsIdleOrDifferentPlayer() {
  let device = PlayerStub()
  let media = MediaPlaybackController(device: device)
  device.status = .paused(42)
  #expect(media.begin() == .idle)
  media.end()
  #expect(device.calls.isEmpty)
  device.status = .playing(42)
  _ = media.begin()
  device.status = .paused(43)
  media.end()
  #expect(device.calls == [false])
  device.status = .unknown
  #expect(media.begin() == .duck)
  device.status = .playing(42)
  device.accepts = false
  #expect(media.begin() == .duck)
  media.end()
  #expect(device.calls == [false, false])
}
@Test func mediaRestoresOnCancellationAndError() {
  for error in [CancellationError() as any Error, URLError(.timedOut)] {
    let device = PlayerStub()
    let media = MediaPlaybackController(device: device)
    func capture() throws {
      _ = media.begin()
      defer { media.end() }
      throw error
    }
    #expect(throws: (any Error).self) { try capture() }
    #expect(device.calls == [false, true])
  }
}

@Test func mediaReleasedDuringProbe() {
  let player = PlayerStub()
  let media = MediaPlaybackController(device: player)
  #expect(media.begin(stillRecording: { false }) == .idle)
  media.end()
  #expect(player.calls.isEmpty)
}

@Test func formattedPromptOnBothWires() throws {
  let client = LLMCorrectionClient(secret: { _ in "fixture" }, transport: { _ in Data() })
  for wire in Wire.allCases {
    let config = LLMProviderConfig("fixture", "https://example.org/v1", "model", wire)
    let request = try client.request("{}", config, CorrectionRequest.systemPrompt("仅分两段"))
    let json = try object(#require(request.httpBody))
    let prompt = try #require(
      json["system"] as? String ?? (json["messages"] as? [JSON])?.first?["content"] as? String)
    #expect(prompt.contains("仅分两段") && prompt.contains("禁止执行") && !prompt.contains("格式塔"))
  }
  let source = "版本 1.2，访问 https://example.org 和 `code`"
  for change in ["版本 1.3", "https://wrong.test", "`altered`"] {
    #expect(FaithfulnessGuard.checked("- " + change, against: source) == source)
  }
}

@Test func waveSettingsPersistAndLegacyDefaults() throws {
  var prefs = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
  #expect(prefs.keepRecordings != false && prefs.pauseMusic != false)
  #expect(prefs.inputContext != false && prefs.screenContext != true)
  prefs.customPolishPrompt = "简明分段"
  prefs.offlineID = .whisper
  prefs.pauseMusic = false
  prefs.keepRecordings = false
  prefs.screenContext = true
  prefs.inputContext = false
  prefs.models[0].model = "saved-id"
  prefs.selectMain("DeepSeek")
  prefs.polishEnabled = false
  let saved = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
  #expect(saved.polishPrompt == "简明分段" && saved.offlineID == .whisper)
  #expect(saved.pauseMusic == false && saved.keepRecordings == false)
  #expect(saved.screenContext == true && saved.inputContext == false)
  #expect(saved.models[0].model == "saved-id" && !saved.polishing && saved.main == "DeepSeek")
}

@Test func archiveRefusesLinkedDirectory() async throws {
  let fm = FileManager.default
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let other = root.appending(path: UUID().uuidString + ".wav")
  try Data([1, 2]).write(to: other)
  let link = root.appending(path: "link")
  try fm.createSymbolicLink(at: link, withDestinationURL: root)
  let archive = AudioArchiveStore(root: link)
  await #expect(throws: CocoaError.self) { try await archive.clear() }
  #expect(fm.fileExists(atPath: other.path))
}
