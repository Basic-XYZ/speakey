import Foundation
import Testing

@testable import SpeakeyCore

@Test func coolNeutrals() {
  for t in [SpeakeyTheme.dark, .light] {
    for rgb in [
      t.base, t.side, t.card, t.raised, t.text, t.secondary, t.muted, t.border, t.accent,
      t.accentInk, t.input, t.shadow,
    ] {
      #expect(rgb >> 16 <= (rgb >> 8 & 255))
      #expect((rgb >> 8 & 255) <= (rgb & 255))
    }
  }
  #expect(SpeakeyTheme.dark.base == 0x0A0C10)
  #expect(SpeakeyTheme.light.base == 0xF6F8FB)
}
@Test func monochromeContrast() {
  #expect(SpeakeyTheme.dark.accent == 0xF8FAFC)
  #expect(SpeakeyTheme.light.accent == 0x0F172A)
  #expect(SpeakeyTheme.dark.accentInk == 0x0A0C10)
  #expect(SpeakeyTheme.light.accentInk == 0xFFFFFF)
  #expect(SpeakeyTheme.dark.input == 0x0C0F15)
  #expect(SpeakeyTheme.light.input == 0xF3F5F9)
  func luminance(_ rgb: Int) -> Double {
    func linear(_ shift: Int) -> Double {
      let v = Double(rgb >> shift & 255) / 255
      return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
  }
  for theme in [SpeakeyTheme.dark, .light] {
    let a = luminance(theme.accent)
    let b = luminance(theme.accentInk)
    #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) > 16)
  }
  #expect(SpeakeyTheme.dark.accent > SpeakeyTheme.dark.raised)
  #expect(SpeakeyTheme.light.accent < SpeakeyTheme.light.side)
}
@Test func quickAdd() {
  #expect(Term(" Speakey ")?.word == "Speakey")
  #expect(Term(" 思微夫特 -> SwiftUI ")?.label == "思微夫特 → SwiftUI")
  for input in [" ", "a ->", " -> b", "a -> b -> c"] { #expect(Term(input) == nil) }
}
@Test func lexiconOrder() {
  let list = [
    Term("a", hits: 7, created: .distantPast)!, Term("b", hits: 1)!,
    Term("c", hits: 20, pending: true)!,
  ]
  #expect(Order.hot.sorted(list).map(\.word) == ["a", "b"])
  #expect(Order.latest.sorted(list).map(\.word) == ["b", "a"])
  #expect(Order.pending.sorted(list).map(\.word) == ["c"])
}
@Test func holdThreshold() {
  var gate = HoldGate()
  gate.press(0)
  #expect((!gate.fire(0.139)) == true)
  #expect((!gate.release()) == true)
  #expect((!gate.fire(1)) == true)
  gate.press(0)
  gate.press(0.08)
  #expect((gate.fire(0.140)) == true)
  #expect((!gate.fire(1)) == true)
  #expect((gate.release()) == true)
  #expect((!gate.release()) == true)
}
@Test @MainActor func modifierSides() {
  #expect(Set(HotkeyMonitor.keys.values).count == 9)
  for (a, b): (UInt16, UInt16) in [(58, 61), (55, 54), (59, 62), (56, 60)] {
    #expect(HotkeyMonitor.keys[a] != HotkeyMonitor.keys[b])
  }
}
@Test func phosphorDecay() {
  let bus = AudioLevelBus()
  bus.publish([Float](repeating: 1, count: 16))
  let peak = bus.read()
  #expect(peak.count == 16)
  #expect(peak.allSatisfy { $0 > 0.8 })
  bus.publish([Float](repeating: 0, count: 16))
  #expect(bus.read()[0] < peak[0])
  #expect(bus.read()[0] > 0.7)
  for _ in 0..<100 { bus.publish([0]) }
  #expect(bus.read()[0] < 0.001)
}
@Test func seedHandshake() throws {
  let seed = VolcSeedASRClient(appID: "app", token: "test", hotwords: ["快语"])
  #expect(try seed.request().value(forHTTPHeaderField: "X-Api-Access-Key") == "test")
  let req = try #require(try object(seed.payload())["request"] as? JSON)
  let corpus = try #require(req["corpus"] as? [String: String])
  let words = try object(Data(corpus["context"]!.utf8))["hotwords"] as? [[String: String]]
  #expect(words == [["word": "快语"]])
  #expect(seed.frame(0x22, Data()) == Data([17, 34, 0, 0, 0, 0, 0, 0]))
}
@Test func seedResponse() throws {
  let data = Data(#"{"result":{"text":"快语"}}"#.utf8)
  let (value, last) = try VolcSeedASRClient.decode(
    Data([17, 147, 16, 0, 255, 255, 255, 255, 0, 0, 0, UInt8(data.count)]) + data)
  #expect(last && value == "快语")
  #expect(throws: SpeechError.self) { try VolcSeedASRClient.decode(Data()) }
}
@Test func funVocabulary() throws {
  let engine = AliyunFunASRClient(key: "test", workspace: "abc", vocabulary: "vocab")
  #expect(try engine.request().url?.host == "abc.cn-beijing.maas.aliyuncs.com")
  let payload = try #require(try object(Data(engine.startMessage().utf8))["payload"] as? JSON)
  #expect((payload["parameters"] as? JSON)?["vocabulary_id"] as? String == "vocab")
}
@Test func qwenSession() throws {
  let engine = AliyunFunASRClient(key: "test", qwen: true)
  #expect(try engine.request().url?.path == "/api-ws/v1/realtime")
  #expect(try engine.startMessage().contains("session.update"))
}
private let primary = LLMProviderConfig("first", "https://relay.example/v1", "model")
private let backup = LLMProviderConfig("second", "https://backup.example/v1", "other", .anthropic)
@Test func relayProtocols() throws {
  let client = LLMCorrectionClient(secret: { _ in "dummy" }, transport: { _ in Data() })
  let a = try client.request("hello", primary, "")
  #expect(a.url?.path == "/v1/chat/completions")
  #expect(a.value(forHTTPHeaderField: "Authorization") == "Bearer dummy")
  #expect(a.timeoutInterval == 8)
  let b = try client.request("hello", backup, "")
  #expect(b.url?.path == "/v1/messages")
  #expect(b.value(forHTTPHeaderField: "x-api-key") == "dummy")
  #expect(try object(b.httpBody!)["system"] != nil)
  #expect(LLMProviderConfig("test", "http://example.com", "model").endpoint == nil)
}
@Test func fallbackAfterTimeout() async throws {
  let client = LLMCorrectionClient(secret: { _ in "dummy" }) { r in
    if r.url?.host == "relay.example" { throw URLError(.timedOut) }
    #expect(r.url?.host == "backup.example")
    return Data(#"{"content":[{"text":"ok"}]}"#.utf8)
  }
  #expect(try await client.correct("嗯", primary: primary, fallback: backup) == "ok")
}
@Test func noRetryOnCancel() async {
  let client = LLMCorrectionClient(secret: { _ in "dummy" }) { r in
    #expect(r.url?.host == "relay.example")
    throw CancellationError()
  }
  await #expect(throws: CancellationError.self) {
    try await client.correct("嗯", primary: primary, fallback: backup)
  }
}
@Test func bypassWithoutCredentials() async throws {
  let client = LLMCorrectionClient(
    secret: { _ in throw SpeechError.credentials }, transport: { _ in throw SpeechError.invalid })
  #expect(try await client.correct("短句", primary: primary) == "短句")
  #expect(!LLMCorrectionClient.bypass("嗯好的", threshold: 25))
  #expect(!LLMCorrectionClient.bypass("好的", threshold: 0))
}
@Test func localCredentialLifecycle() throws {
  let store = credentialFixture()
  defer { try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent()) }
  #expect(!store.configured("test"))
  try store.set("other", "  ")
  #expect(!store.configured("other"))
  #expect(try store.read("test") == nil)
  try store.set("test", "fixture")
  #expect(try store.read("test") == "fixture")
  #expect(store.configured("test"))
  try store.set("test", "更新")
  #expect(try store.read("test") == "更新")
  try store.remove("test")
  try store.remove("test")
  #expect(!store.configured("test"))
  #expect(try store.read("other") == "  ")
  #expect(try store.read("test") == nil)
}
private struct Disconnected: ASRProvider {
  func transcribe(_ audio: AudioStream) async throws -> String {
    throw URLError(.notConnectedToInternet)
  }
}
@Test func offlineRouting() async {
  let stream = AudioStream { $0.finish() }
  await #expect(throws: SpeechError.offline) {
    try await ASRRouter(Disconnected(), automatic: true).transcribe(stream)
  }
  await #expect(throws: URLError.self) {
    try await ASRRouter(Disconnected(), automatic: false).transcribe(stream)
  }
}
@Test func primarySuccess() async throws {
  let client = LLMCorrectionClient(secret: { _ in "dummy" }) { r in
    #expect(r.url?.host == "relay.example")
    return Data(#"{"choices":[{"message":{"content":"快语"}}]}"#.utf8)
  }
  #expect(try await client.correct("嗯", primary: primary, fallback: backup) == "快语")
}
@Test func accountIsolation() {
  var config = primary
  config.base = "https://example.org/v1"
  #expect(config.account != primary.account)
  config.base = "https://user:pass@example.org/v1"
  #expect(config.endpoint == nil)
}

@Test func toastResetAndDismiss() {
  let start = ContinuousClock.now
  var state = ToastState()
  state.show("已保存", at: start)
  let initial = state.revision
  state.expire(initial, at: start.advanced(by: .milliseconds(2599)))
  #expect(state.message == "已保存")
  state.show("已保存", at: start.advanced(by: .seconds(1)))
  let renewed = state.revision
  state.expire(initial, at: start.advanced(by: .seconds(5)))
  #expect(state.message == "已保存")
  state.expire(renewed, at: start.advanced(by: .milliseconds(3600)))
  #expect(state.message.isEmpty && state.deadline == nil)
  state.show("提示", at: start)
  state.show("", at: start)
  #expect(state.message.isEmpty && state.deadline == nil)
}

@Test func inkPaperAndShadows() {
  let dark = SpeakeyTheme.dark
  let white = SpeakeyTheme.light
  #expect(dark.card == 0x12151D && dark.side == dark.card)
  #expect(white.card == 0xFFFFFF && white.side == white.card)
  #expect(dark.shadow == 0x263042 && white.shadow == 0x0F172A)
  #expect(dark.border == 0xE2E8F0 && dark.lineOpacity == 0.72)
  #expect(white.border == 0x0F172A && white.lineOpacity == 1)
  #expect(dark.dotOpacity == 0.06 && white.dotOpacity == 0.065)
}

@Test func compactBubbleHasShadowClearance() {
  typealias M = ComicHUDMetrics
  #expect(M.bodyWidth == 168 && M.bodyHeight == 30 && M.tail == 6)
  #expect(M.waveWidth == 64 && M.waveHeight == 16)
  #expect(M.panelWidth == 220 && M.panelHeight == 80)
  let margin = M.offset + M.outline / 2
  #expect(M.panelHeight >= M.bodyHeight + M.tail + 3 + 26 + 2 * margin)
  #expect(M.panelWidth > M.bodyWidth + 2 * margin)
}
