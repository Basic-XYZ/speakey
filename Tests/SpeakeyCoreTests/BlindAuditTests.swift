import Foundation
import Synchronization
import Testing

@testable import SpeakeyCore

@Test func seedWireFormatAndSequence() throws {
  let seed = VolcSeedASRClient(apiKey: "fixture", hotwords: [])
  let request = try seed.request()
  #expect(
    request.url?.absoluteString == "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")
  #expect(request.value(forHTTPHeaderField: "X-Api-Sequence") == nil)
  let payload = try seed.payload()
  let parsed = try object(payload)
  let audio = try #require(parsed["audio"] as? JSON)
  #expect(audio["codec"] as? String == "raw")
  #expect(audio["format"] as? String == "pcm")
  #expect(audio["channel"] as? Int == 1)
  #expect(audio["bits"] as? Int == 16)
  #expect(audio["rate"] as? Int == 16000)
  let req = try #require(parsed["request"] as? JSON)
  #expect(req["result_type"] as? String == "full")
  #expect(req["corpus"] == nil)
  #expect(seed.frame(0x10, payload).prefix(4) == Data([0x11, 0x10, 0x10, 0]))
  #expect(
    seed.frame(0x20, Data(repeating: 0, count: 3200)).prefix(8)
      == Data([0x11, 0x20, 0, 0, 0, 0, 12, 128]))
  #expect(seed.frame(0x22, Data()) == Data([0x11, 0x22, 0, 0, 0, 0, 0, 0]))
}

@Test func seedResponseValidation() throws {
  let gzip = Data(base64Encoded: "H4sIAAAAAAAC/6tWKkotLs0pUbKqVipJrQDSSvnZSrW1AM9UzAYYAAAA")!
  // Both flags=0x3 (0x93) and flags=0x2 (0x92) include a 4-byte sequence number before payload size.
  for headerByte1: UInt8 in [0x93, 0x92] {
    let packet =
      Data([0x11, headerByte1, 0x11, 0, 255, 255, 255, 255, 0, 0, 0, UInt8(gzip.count)]) + gzip
    let (text, final) = try VolcSeedASRClient.decode(packet)
    #expect(final && text == "ok")
  }
  let packet = Data([0x11, 0x93, 0x11, 0, 255, 255, 255, 255, 0, 0, 0, UInt8(gzip.count)]) + gzip
  var padded = Data([0]) + packet
  padded.removeFirst()
  #expect(try VolcSeedASRClient.decode(padded).0 == "ok")
  let error = Data([0x11, 0xf0, 0, 0, 0, 0, 0, 42, 0, 0, 0, 2, 123, 125])
  #expect(throws: SeedServerError(code: 42)) { try VolcSeedASRClient.decode(error) }
  for (index, byte) in [(0, 0x21), (0, 0x10), (1, 0x94), (2, 0x12), (11, 0), (12, 0)] {
    var bad = packet
    bad[index] = UInt8(byte)
    #expect(throws: SpeechError.invalid) { try VolcSeedASRClient.decode(bad) }
  }
}

@Test func routeChangeAndInvalidRates() {
  #expect(AudioCaptureEngine.validInput(rate: 48000, channels: 2))
  #expect(!AudioCaptureEngine.validInput(rate: 48000, channels: 0))
  for rate in [0.0, -1.0, Double.nan, Double.infinity, 1] {
    #expect(!AudioCaptureEngine.validInput(rate: rate, channels: 1))
  }
  // Bluetooth A2DP bypass protects music playback quality when a built-in mic exists and lid is open.
  #expect(
    AudioCaptureEngine.shouldBypassBluetoothInput(
      inputTransport: 0x626c_7565, outputTransport: 0x626c_7565, hasBuiltInInput: true))
  #expect(
    !AudioCaptureEngine.shouldBypassBluetoothInput(
      inputTransport: 0x626c_7565, outputTransport: 0x626c_7565, hasBuiltInInput: true,
      isClamshellClosed: true))
  #expect(
    !AudioCaptureEngine.shouldBypassBluetoothInput(
      inputTransport: 0x626c_7565, outputTransport: 0x626c_7565, hasBuiltInInput: false))
  #expect(
    !AudioCaptureEngine.shouldBypassBluetoothInput(
      inputTransport: 0x626c_746e, outputTransport: 0x626c_7565, hasBuiltInInput: true))
  // Bluetooth AVRCP / external devices also need volume scalar ducking in addition to HAL mute.
  #expect(
    SystemAudioDucker.shouldAlsoDuckVolumeScalar(
      outputTransport: 0x626c_7565, didSetHardwareMute: true))
  #expect(
    !SystemAudioDucker.shouldAlsoDuckVolumeScalar(
      outputTransport: 0x626c_746e, didSetHardwareMute: true))
  #expect(
    SystemAudioDucker.shouldAlsoDuckVolumeScalar(
      outputTransport: 0x626c_746e, didSetHardwareMute: false))
}

@Test func streamingTimeoutCancelsBlockedRequest() async {
  let cancelled = Mutex(false)
  await #expect(throws: URLError.self) {
    try await streamingDeadline(.milliseconds(10), cancel: { cancelled.withLock { $0 = true } }) {
      try await Task.sleep(for: .seconds(10))
    }
  }
  #expect(cancelled.withLock { $0 })
}

@Test func llmRejectsCancelledSuccess() async {
  let client = LLMCorrectionClient(secret: { _ in "fixture" }) { _ in
    withUnsafeCurrentTask { $0?.cancel() }
    return Data(#"{"choices":[{"message":{"content":"late"}}]}"#.utf8)
  }
  let task = Task {
    try await client.correct("测试", primary: LLMProviderConfig.presets[0], threshold: 0)
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func faithfulnessRejectsSeverelyTruncatedParagraph() {
  let raw = "上午安排客户访谈，下午和团队一起整理访谈结论，下班前把修改意见发给设计同事。"
  #expect(FaithfulnessGuard.checked("上午安排客户访谈。", against: raw) == raw)
}

@Test func credentialOrModelChangesInvalidateProbeResults() {
  var tickets = ProbeTickets<String>()
  let first = tickets.begin("A")
  let second = tickets.begin("A")
  let unrelated = tickets.begin("B")
  #expect(!tickets.isCurrent(first, for: "A"))
  #expect(tickets.isCurrent(second, for: "A"))
  tickets.invalidate()
  #expect(!tickets.isCurrent(second, for: "A"))
  #expect(!tickets.isCurrent(unrelated, for: "B"))
}
