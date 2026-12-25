import Foundation
import Testing

@testable import SpeakeyCore

private struct MockASR: ASRProvider {
  let run: @Sendable (AudioStream) async throws -> String
  func transcribe(_ audio: AudioStream) async throws -> String { try await run(audio) }
}

private func tempDir() -> URL {
  FileManager.default.temporaryDirectory.appending(path: "speakey-test-" + UUID().uuidString)
}

// MARK: - 1. Crash-Safe StreamingAudioVault & 600s Long-Form Storage

@Test func streamingVaultWritesIncrementallyAndRecoversOrphanedCrashParts() throws {
  let dir = tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  // Normal incremental streaming write + offset readback
  let id = UUID()
  let vault = try StreamingAudioVault(id: id, root: dir)
  let part1 = Data(repeating: 0x12, count: 20_000)
  let part2 = Data(repeating: 0x34, count: 12_000)
  vault.append(part1)
  vault.append(part2)
  let artifact = try #require(vault.finalize(discard: false))
  #expect(artifact.id == id)
  #expect(artifact.pcmBytes == 32_000)
  #expect(abs(artifact.durationSeconds - 1.0) < 0.01)
  #expect(try StreamingAudioVault.readPCM(from: artifact.url) == part1 + part2)
  #expect(try StreamingAudioVault.readPCM(from: artifact.url, byteOffset: 20_000) == part2)

  // Simulate abrupt crash: raw `.part.wav` with 0-byte WAV header + 1s of PCM on disk
  let crashID = UUID()
  let crashFile = dir.appending(path: crashID.uuidString + ".part.wav")
  let crashPCM = Data(repeating: 0x56, count: 32_000)
  try (StreamingAudioVault.makeWAVHeader(pcmByteCount: 0) + crashPCM).write(to: crashFile)

  // Also create a tiny <0.2s stub that should be cleaned up automatically
  let tinyID = UUID()
  let tinyFile = dir.appending(path: tinyID.uuidString + ".part.wav")
  try (StreamingAudioVault.makeWAVHeader(pcmByteCount: 0) + Data(repeating: 0x01, count: 1000))
    .write(to: tinyFile)

  let recovered = StreamingAudioVault.recoverOrphanedParts(in: dir)
  #expect(recovered.count == 1)
  #expect(recovered[0].id == crashID)
  #expect(recovered[0].pcmBytes == 32_000)
  #expect(!FileManager.default.fileExists(atPath: tinyFile.path))
  #expect(try StreamingAudioVault.readPCM(from: recovered[0].url) == crashPCM)
}

@Test func archiveStoreSupportsMultiMinuteRecordingsBeyond90Seconds() async throws {
  let dir = tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let store = AudioArchiveStore(root: dir)
  // 120 seconds of 16kHz Int16 PCM = 3,840,000 bytes (> old 90s 2,880,000 B ceiling)
  let id = UUID()
  let pcm = Data(repeating: 0x22, count: 120 * 16_000 * 2)
  try await store.save(pcm, id: id)
  #expect(await store.exists(id: id))
  let loaded = try await store.loadPCM(id: id)
  #expect(loaded.count == pcm.count)
  #expect(StreamingAudioVault.maxDurationSeconds == 600)
}

// MARK: - 2. Resilient Long-Form Segment Rotation & Zero-Loss 4-Tier Recovery

@Test func resilientSessionRotatesSegmentsAndPreservesZeroAudioOnTotalOutage() async throws {
  let dir = tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  // A) Proactive segment rotation stitches multiple segments seamlessly
  actor SegmentCounter {
    var count = 0
    func next() -> Int {
      count += 1
      return count
    }
  }
  let counter = SegmentCounter()
  let vault1 = try StreamingAudioVault(root: dir)
  let session1 = ResilientASRSession(
    makeCloudProvider: { onPartial in
      MockASR { stream in
        var bytes = 0
        for try await chunk in stream { bytes += chunk.count }
        let idx = await counter.next()
        let text = "第\(idx)段"
        onPartial(text, true)
        return bytes > 0 ? text : ""
      }
    },
    automaticOffline: false,
    segmentMaxBytes: 32_000
  )
  let longStream = AudioStream { sink in
    for _ in 0..<3 {
      let chunk = Data(repeating: 0x11, count: 32_000)
      vault1.append(chunk)
      sink.yield(chunk)
    }
    sink.finish()
  }
  let res1 = try await session1.run(audio: longStream, vault: vault1, retainOnSuccess: false)
  #expect(res1.outcome == .completed(text: "第1段第2段第3段", usedLocal: false, recoveredFromDrop: false))

  // B) Complete network outage + no offline provider -> preserves audio artifact instead of throwing away speech!
  let vault2 = try StreamingAudioVault(root: dir)
  let session2 = ResilientASRSession(
    makeCloudProvider: { _ in
      MockASR { _ in throw URLError(.notConnectedToInternet) }
    },
    automaticOffline: false,
    localProvider: nil
  )
  let outageStream = AudioStream { sink in
    let chunk = Data(repeating: 0x77, count: 32_000)
    vault2.append(chunk)
    sink.yield(chunk)
    sink.finish()
  }
  let res2 = try await session2.run(audio: outageStream, vault: vault2, retainOnSuccess: true)
  if case .preservedAudio(_, let saved, _) = res2.outcome {
    #expect(saved.pcmBytes == 32_000)
    #expect(FileManager.default.fileExists(atPath: saved.url.path))
  } else {
    Issue.record("Expected .preservedAudio on total outage, got \(res2.outcome)")
  }
}

@Test func localOfflineProviderChunksLongAudioWithoutTruncation() async throws {
  actor ChunkRecorder {
    var sizes: [Int] = []
    func add(_ size: Int) -> Int {
      sizes.append(size)
      return sizes.count
    }
  }
  let recorder = ChunkRecorder()
  let local = LocalOfflineASRProvider(
    model: nil, adapter: nil,
    apple: { chunk in
      let idx = await recorder.add(chunk.count)
      return "片\(idx)"
    })
  // 100s PCM -> should split into 45s + 45s + 10s = 3 chunks
  let pcm = Data(repeating: 0x05, count: 100 * 16_000 * 2)
  let text = try await local.transcribePCM(pcm)
  #expect(text == "片1片2片3")
  let sizes = await recorder.sizes
  #expect(sizes == [45 * 32_000, 45 * 32_000, 10 * 32_000])
}

// MARK: - 3. Seed-ASR Two-Pass, Gzip, Dialog Context & Cold-Start Pre-Roll

@Test func seedASRTwoPassGzipDialogContextAndDefiniteDecoding() throws {
  let seed = VolcSeedASRClient(
    apiKey: "test-key", hotwords: ["Speakey"], dialogContext: ["上一句关于架构讨论"],
    enableNonstream: true)
  let payload = try seed.payload()
  let parsed = try object(payload)
  let req = try #require(parsed["request"] as? JSON)
  #expect(req["enable_nonstream"] as? Bool == true)
  #expect(req["enable_ddc"] as? Bool == false)
  let corpus = try #require(req["corpus"] as? [String: String])
  let ctx = try object(Data(corpus["context"]!.utf8))
  #expect(ctx["context_type"] as? String == "dialog_ctx")

  // Gzip compression flag is set (0x11 for init JSON, 0x01 for audio PCM)
  let gzipAudio = seed.gzipFrame(0x20, Data(repeating: 0x00, count: 3200))
  #expect(gzipAudio[2] == 0x01)
  #expect(gzipAudio.count < 3200)

  // Decode definite utterance flag from gzipped server frame
  let jsonResp = Data(#"{"result":{"text":"你好世界","utterances":[{"definite":true}]}}"#.utf8)
  let compressed = VolcSeedASRClient.gzipCompress(jsonResp)
  var len = UInt32(compressed.count).bigEndian
  let packet =
    Data([0x11, 0x91, 0x11, 0, 0, 0, 0, 1]) + withUnsafeBytes(of: &len) { Data($0) } + compressed
  let decoded = try VolcSeedASRClient.decodePacket(packet)
  #expect(decoded.text == "你好世界")
  #expect(decoded.isDefinite == true)
  #expect(decoded.isFinal == false)

  // Cold-start thermal silence pre-roll
  let preRoll = AudioCaptureEngine.coldStartLeadingSilencePCM16(durationMs: 160)
  #expect(preRoll.count == 5120)
}

// MARK: - 4. Dual-Slot Speculative Polisher & 4-Whitelist Guarded Patch Reuse

@Test @MainActor func dualSlotSpeculativeHitsAndGuardedPatchReuse() async {
  // Primary exact / normalized hit
  let p1 = DualSlotSpeculativePolisher()
  p1.setPrimary(draft: "明天三点开会") { _ in .init(text: "明天 3 点开会。", elapsedMs: 180) }
  let hit1 = await p1.resolve(finalASR: "明天3点开会。")
  #expect(hit1?.text == "明天 3 点开会。")
  #expect(hit1?.hitKind == "hit-primary")

  // Hedge non-destructively beats primary when trailing words arrive
  let p2 = DualSlotSpeculativePolisher()
  p2.setPrimary(draft: "明天开会") { _ in .init(text: "明天开会。", elapsedMs: 180) }
  p2.offerIntermediate(draft: "明天开会讨论架构") { _ in .init(text: "明天开会讨论架构。", elapsedMs: 210) }
  let hit2 = await p2.resolve(finalASR: "明天开会讨论架构")
  #expect(hit2?.text == "明天开会讨论架构。")
  #expect(hit2?.hitKind == "hit-hedge")

  // 0ms guarded patch reuse: tail particle & unique-anchor midSub
  let tailPatched = DualSlotSpeculativePolisher.guardedPatchReuse(
    specDraft: "今天下午开会", finalASR: "今天下午开会吧", specOutput: "今天下午开会。")
  #expect(tailPatched?.output == "今天下午开会吧。")
  #expect(tailPatched?.kind == "tailParticle")

  let midPatched = DualSlotSpeculativePolisher.guardedPatchReuse(
    specDraft: "我们讨论系统性能问题", finalASR: "我们讨论系统安全问题", specOutput: "我们讨论系统性能问题。")
  #expect(midPatched?.output == "我们讨论系统安全问题。")
  #expect(midPatched?.kind == "midSub")

  // Unsafe self-repair must NOT be patched blindly
  let rejected = DualSlotSpeculativePolisher.guardedPatchReuse(
    specDraft: "今天下午不对改成明天", finalASR: "今天下午不对改成后天", specOutput: "明天。")
  #expect(rejected == nil)
}

// MARK: - 5. Doubao Polish Prompt, FaithfulnessGuard ITN/Self-Repair, Long Timeout & MemoryStore v3

@Test func doubaoPolishPromptFaithfulnessAndLongTextBudget() throws {
  // Complexity routing
  #expect(CorrectionRequest.isCompactSingleClause("明天下午三点开会"))
  #expect(!CorrectionRequest.isCompactSingleClause("第一先把前端改好，第二把后台告警加上"))

  // FaithfulnessGuard allows Chinese->Arabic ITN & self-repair while rejecting English->Chinese translation & 42->43
  let itn = FaithfulnessGuard.checked(
    "第 1 个问题，下午 3 点半开会。", against: "第一个问题下午三点半开会")
  #expect(itn == "第 1 个问题，下午 3 点半开会。")

  let repair = FaithfulnessGuard.checked(
    "帮我约周四下午 3 点吧。", against: "嗯帮我约一下周三下午2点不对周三我不在改成周四下午3点吧")
  #expect(repair == "帮我约周四下午 3 点吧。")

  let blockedTrans = FaithfulnessGuard.checked(
    "你好世界这是翻译结果", against: "Hello world please do not translate this sentence")
  #expect(blockedTrans == "Hello world please do not translate this sentence")

  // Dynamic long-text timeout & max_tokens scaling
  #expect(LLMCorrectionClient.recommendedTimeout(for: 50) == 8)
  #expect(LLMCorrectionClient.recommendedTimeout(for: 1000) >= 18)
  #expect(LLMCorrectionClient.recommendedMaxTokens(for: 1500, model: "deepseek-flash") > 2048)

  // XML user content attaches static 1-turn few-shot anti-Q&A anchor
  let client = LLMCorrectionClient(secret: { _ in "dummy" }, transport: { _ in Data() })
  let req = try client.request(
    "<scene>通用</scene>\n<raw_speech>明天打车还是坐地铁</raw_speech>",
    LLMProviderConfig("DeepSeek", "https://api.deepseek.com/v1", "deepseek-flash"),
    CorrectionRequest.doubaoSystemPrompt(nil, compact: true))
  let body = try object(try #require(req.httpBody))
  let messages = try #require(body["messages"] as? [[String: String]])
  #expect(messages.count == 4)  // system + few-shot user + few-shot assistant + actual user
}

@Test func memoryStoreV3PendingAudioExclusionAndSameAppRecentContext() async throws {
  let store = try MemoryStore()
  let now = Date()

  // Pending audio record must NOT pollute progression word count
  var pending = Record(
    "", "【录音已保全 · 30 秒】", .CODE, seconds: 30, pendingAudio: true)
  pending.bundleID = "com.apple.TextEdit"
  pending.appName = "TextEdit"
  try await store.commitRecord(pending, hits: [])

  #expect(try await store.pendingAudioRecords().count == 1)
  #expect(try await store.progression(now: now).totalChars == 0)

  // Once retranscribed, pendingAudio clears and progression counts recovered characters!
  try await store.updateTranscript(
    pending.id, raw: "测试找回", pass1: "测试找回", result: "测试找回成功。", fixes: [],
    pendingAudio: false)
  #expect(try await store.pendingAudioRecords().isEmpty)
  #expect(try await store.progression(now: now).totalChars == 7)

  // Same-app 120s TTL recentOutputs isolates apps and expires stale records
  var otherApp = Record("别的", "别的应用内容", .CHAT, seconds: 3)
  otherApp.bundleID = "com.tencent.xinWeChat"
  otherApp.date = now
  try await store.commitRecord(otherApp, hits: [])

  var stale = Record("旧", "很久以前的话", .CODE, seconds: 3)
  stale.bundleID = "com.apple.TextEdit"
  stale.date = now.addingTimeInterval(-200)
  try await store.commitRecord(stale, hits: [])

  let recent = try await store.recentOutputs(
    bundleID: "com.apple.TextEdit", maxAgeSeconds: 120, limit: 2, now: now)
  #expect(recent == ["测试找回成功。"])
}

@Test func customStyleControlsEffectOnlyAndLiveCapsuleFitsPanelClearance() {
  // Custom style only swaps <polish_style> content without altering strategy instructions or compact routing.
  for compact in [false, true] {
    let defaultPrompt = CorrectionRequest.doubaoSystemPrompt(nil, compact: compact)
    let customPrompt = CorrectionRequest.doubaoSystemPrompt("使用简洁口吻，每段不超过两句", compact: compact)
    #expect(defaultPrompt.contains("<polish_style>"))
    #expect(customPrompt.contains("<polish_style>\n使用简洁口吻，每段不超过两句\n</polish_style>"))
    #expect(customPrompt.contains("不得改变或覆盖上方任何纠错、保真与安全策略"))
    let expectedStrategyHead =
      compact ? CorrectionRequest.compactInstruction : CorrectionRequest.structuredInstruction
    #expect(defaultPrompt.hasPrefix(expectedStrategyHead))
    #expect(customPrompt.hasPrefix(expectedStrategyHead))
  }

  // Short-phrase bypass strategy remains deterministic regardless of custom style existence.
  let cleanShort = Pass1([], scope: .CHAT).apply("好的收到")
  #expect(cleanShort.bypass(25))

  // Expanded live-caption capsule (204 x 30 pt) keeps full shadow & border clearance inside 220 x 80 pt HUD panel.
  typealias M = ComicHUDMetrics
  let margin = M.offset + M.outline / 2
  #expect(M.liveBodyWidth > M.bodyWidth)
  #expect(M.panelWidth > M.liveBodyWidth + 2 * margin)
}

@Test func cancelledDrainNeverReturnsAnOfflineBadgeOrStartsReplay() async throws {
  let dir = tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let vault = try StreamingAudioVault(root: dir)
  let pcm = Data(repeating: 1, count: 32000)
  vault.append(pcm)
  let (ready, signal) = AsyncStream<Void>.makeStream()
  let session = ResilientASRSession(makeCloudProvider: { _ in
    MockASR { stream in
      for try await _ in stream {}
      signal.yield()
      try await Task.sleep(for: .milliseconds(150))
      throw URLError(.timedOut)
    }
  }, automaticOffline: false)
  let task = Task {
    try await session.run(audio: AudioStream { $0.yield(pcm); $0.finish() },
      vault: vault, retainOnSuccess: true)
  }
  for await _ in ready { break }
  task.cancel()
  await #expect(throws: CancellationError.self) { _ = try await task.value }
}

@Test func stalledFinalResponsePreservesAudioAndRejectsLateSuccess() async throws {
  let dir = tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let vault = try StreamingAudioVault(root: dir)
  let pcm = Data(repeating: 2, count: 32000)
  vault.append(pcm)
  let session = ResilientASRSession(makeCloudProvider: { _ in
    MockASR { stream in
      for try await _ in stream {}
      try? await Task.sleep(for: .seconds(3))
      return "过期结果"
    }
  }, automaticOffline: false, drainTimeout: .milliseconds(40))
  let start = ContinuousClock.now
  let result = try await session.run(audio: AudioStream { $0.yield(pcm); $0.finish() },
    vault: vault, retainOnSuccess: false)
  #expect(start.duration(to: .now) < .seconds(1))
  guard case .preservedAudio(_, let saved, _) = result.outcome else {
    Issue.record("Expected a pending recording")
    return
  }
  #expect(try StreamingAudioVault.readPCM(from: saved.url, byteOffset: 0) == pcm)
}
