import Foundation
import Testing

@testable import SpeakeyCore

@Test func whisperConditionerBoostsOfficeWhisperStripsRumbleAndProtectsSilenceAndLoudSpeech() {
  var conditioner = WhisperSpeechConditioner()
  let frameSize = 320  // 20 ms @ 16 kHz

  // 1. Stationary ultra-quiet ambient floor (~ -72 dBFS low-freq hum): should NOT trigger whisper boost.
  var ambient = [Int16](repeating: 0, count: frameSize)
  for f in 0..<10 {
    for i in 0..<frameSize {
      let t = Float(f * frameSize + i) / 16_000.0
      ambient[i] = Int16(8.0 * sin(2 * .pi * 60.0 * t))
    }
    let rep = ambient.withUnsafeMutableBufferPointer {
      conditioner.processInPlace($0.baseAddress!, count: $0.count)
    }
    #expect(rep.appliedGain < 1.15)
    #expect(rep.isWhisperBoosted == false)
  }

  // 2. Unvoiced office whisper (~ -46 dBFS high-frequency 2.6 kHz + 3.9 kHz sibilant/formant energy + 50 Hz desk rumble):
  // Should strip the 50 Hz rumble and boost the whisper cleanly (> 4x).
  var whisperPeakOut: Int16 = 0
  var lastWhisperReport = WhisperSpeechConditioner.FrameReport(
    postFilterRMS: 0, appliedGain: 1, isSpeechOrWhisper: false, isWhisperBoosted: false)
  for f in 0..<12 {
    var frame = [Int16](repeating: 0, count: frameSize)
    for i in 0..<frameSize {
      let t = Float(f * frameSize + i) / 16_000.0
      // 170 Int16 amplitude (~0.0052 full scale, -45.7 dBFS) high-band whisper + 50 Hz rumble
      let whisperWave =
        120.0 * sin(2 * .pi * 2650.0 * t)
        + 85.0 * sin(2 * .pi * 3920.0 * t)
        + 40.0 * sin(2 * .pi * 50.0 * t)
      frame[i] = Int16(whisperWave)
    }
    lastWhisperReport = frame.withUnsafeMutableBufferPointer {
      conditioner.processInPlace($0.baseAddress!, count: $0.count)
    }
    for s in frame {
      let mag = s == Int16.min ? Int16.max : abs(s)
      if mag > whisperPeakOut { whisperPeakOut = mag }
    }
  }
  #expect(lastWhisperReport.isSpeechOrWhisper == true)
  #expect(lastWhisperReport.isWhisperBoosted == true)
  #expect(lastWhisperReport.appliedGain > 4.5)
  #expect(whisperPeakOut > 750)
  #expect(conditioner.detectedWhisperFrames > 0)

  // 3. Sudden normal/loud voiced burst (-12 dBFS) immediately pulls gain back toward 1.0x without Int16 clipping.
  var loudReport = lastWhisperReport
  for f in 0..<8 {
    var loud = [Int16](repeating: 0, count: frameSize)
    for i in 0..<frameSize {
      let t = Float(f * frameSize + i) / 16_000.0
      loud[i] = Int16(8200.0 * sin(2 * .pi * 420.0 * t))
    }
    loudReport = loud.withUnsafeMutableBufferPointer {
      conditioner.processInPlace($0.baseAddress!, count: $0.count)
    }
    #expect(loud.allSatisfy { abs(Int($0)) <= 32767 })
  }
  #expect(loudReport.appliedGain < 1.25)
}

private actor WhisperRescueCloudStub: ASRProvider {
  private(set) var calls = 0
  private(set) var peakAmplitudes: [Int] = []

  func transcribe(_ audio: AudioStream) async throws -> String {
    calls += 1
    var peak = 0
    for try await chunk in audio {
      chunk.withUnsafeBytes { raw in
        let buf = raw.bindMemory(to: Int16.self)
        for s in buf {
          let m = abs(Int(s))
          if m > peak { peak = m }
        }
      }
    }
    peakAmplitudes.append(peak)
    // Simulate cloud VAD dropping ultra-quiet first pass (< 600 Int16 peak) and recognizing boosted second pass!
    if peak < 600 {
      throw SpeechError.silence
    }
    return "帮我重构一下登录模块。"
  }
}

@Test func resilientSessionRescuesFaintWhisperOnSecondPassAndRejectsTrueSilence() async throws {
  let fm = FileManager.default
  let dir = fm.temporaryDirectory.appending(
    path: "speakey-whisper-rescue-\(UUID().uuidString)", directoryHint: .isDirectory)
  try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  defer { try? fm.removeItem(at: dir) }

  // Case A: Faint syllable-modulated whisper (~500 ms) rescued on 2nd pass after 1st-pass streaming VAD silence.
  let stub = WhisperRescueCloudStub()
  let whisperID = UUID()
  let vault = try StreamingAudioVault(id: whisperID, root: dir)

  var whisperPCM = Data()
  let totalSamples = 9600  // 600 ms @ 16 kHz
  for i in 0..<totalSamples {
    let t = Float(i) / 16_000.0
    // Syllable envelope: active during 100..260ms and 320..500ms, quiet ambient floor elsewhere.
    let inSyllable = (i >= 1600 && i <= 4160) || (i >= 5120 && i <= 8000)
    let val: Int16 =
      inSyllable
      ? Int16(95.0 * sin(2 * .pi * 2400.0 * t) + 65.0 * sin(2 * .pi * 3700.0 * t))
      : Int16((i & 1) == 0 ? 2 : -2)
    var le = val.littleEndian
    withUnsafeBytes(of: &le) { whisperPCM.append(contentsOf: $0) }
  }
  #expect(WhisperSpeechConditioner.secondPassWhisperBoost(pcm: whisperPCM) != nil)

  let (stream, cont) = AudioStream.makeStream()
  for offset in stride(from: 0, to: whisperPCM.count, by: 3200) {
    let slice = Data(whisperPCM[offset..<min(whisperPCM.count, offset + 3200)])
    vault.append(slice)
    cont.yield(slice)
  }
  cont.finish()

  let session = ResilientASRSession(
    makeCloudProvider: { _ in stub },
    automaticOffline: false
  )
  let (outcome, _) = try await session.run(audio: stream, vault: vault, retainOnSuccess: false)
  #expect(outcome == .completed(text: "帮我重构一下登录模块。", usedLocal: false, recoveredFromDrop: false))
  #expect(await stub.calls == 2)
  let peaks = await stub.peakAmplitudes
  #expect(peaks.count == 2 && peaks[0] < 600 && peaks[1] > 1200)

  // Case B: Pure dead-air silence (~500 ms) with healthy network must throw `SpeechError.silence`
  // and delete the temporary WAV rather than saving a false "网络异常" pending-audio card.
  let silentStub = WhisperRescueCloudStub()
  let silentID = UUID()
  let silentURL = dir.appending(path: silentID.uuidString + ".wav")
  let silentVault = try StreamingAudioVault(id: silentID, root: dir)
  let silentPCM = Data(repeating: 0, count: 16_000)  // 500 ms of pure zeros
  #expect(WhisperSpeechConditioner.secondPassWhisperBoost(pcm: silentPCM) == nil)

  let (sStream, sCont) = AudioStream.makeStream()
  silentVault.append(silentPCM)
  sCont.yield(silentPCM)
  sCont.finish()

  let silentSession = ResilientASRSession(
    makeCloudProvider: { _ in silentStub },
    automaticOffline: false
  )
  var caughtSilence = false
  do {
    _ = try await silentSession.run(audio: sStream, vault: silentVault, retainOnSuccess: true)
  } catch SpeechError.silence {
    caughtSilence = true
  }
  #expect(caughtSilence == true)
  #expect(!fm.fileExists(atPath: silentURL.path))
}

@Test func chatPunctuationNormalizerRemovesBoomerPeriodsAndStiffSemicolonsOnlyInChatScope() {
  // 1. Expanded IM app detection
  #expect(ContextHarvester.scope("com.tencent.xinWeChat", "微信") == .CHAT)
  #expect(ContextHarvester.scope("com.tencent.qq", "QQ") == .CHAT)
  #expect(ContextHarvester.scope("com.apple.MobileSMS", "信息") == .CHAT)
  #expect(ContextHarvester.scope("ru.keepcoder.Telegram", "Telegram") == .CHAT)
  #expect(ContextHarvester.scope("com.tencent.WeWorkMac", "企业微信") == .CHAT)
  #expect(ContextHarvester.scope("com.todesktop.230313mzl4w4u92", "Cursor") == .CODE)
  #expect(ContextHarvester.scope("notion.id", "Notion") == .DOCS)

  // 2. Short conversational chat acknowledgements lose both stiff comma and trailing period
  #expect(
    ChatPunctuationNormalizer.normalize("好的，我马上看一下。", scope: .CHAT)
      == "好的 我马上看一下"
  )
  #expect(
    ChatPunctuationNormalizer.normalize("收到，下午 3 点见。", scope: .CHAT)
      == "收到 下午 3 点见"
  )
  #expect(
    ChatPunctuationNormalizer.normalize("嗯，那先这样。", scope: .CHAT)
      == "嗯 那先这样"
  )

  // 3. Stiff semicolons soften to natural commas, multi-line periods strip, questions/exclamations/URLs/versions stay intact
  let multiLineChat = "我刚问了后端；他们说 v1.2.0 已经上预发了。\n你拉一下 https://example.com 测测看？"
  #expect(
    ChatPunctuationNormalizer.normalize(multiLineChat, scope: .CHAT)
      == "我刚问了后端，他们说 v1.2.0 已经上预发了\n你拉一下 https://example.com 测测看？"
  )

  // 4. DOCS and CODE scopes remain 100% untouched
  #expect(
    ChatPunctuationNormalizer.normalize("好的，我马上看一下。", scope: .DOCS)
      == "好的，我马上看一下。"
  )
  #expect(
    ChatPunctuationNormalizer.normalize("好的，我马上看一下。", scope: .CODE)
      == "好的，我马上看一下。"
  )
}

@Test func oneShotAutoConfirmPassiveLearningActivatesImmediatelyForNextDictation() async throws {
  let db = try MemoryStore()
  let candidate = try #require(
    PassiveLearner.candidate("刚刚找林嘉木聊了一下", "刚刚找林珈沐聊了一下", scope: .CHAT)
  )
  #expect(candidate.source == "嘉木" && candidate.word == "珈沐")

  // One-shot `autoConfirm: true` promotes straight to active (`pending == false`) on the first user edit.
  let learned = try #require(try await db.observe(candidate, autoConfirm: true))
  #expect(learned.pending == false)
  #expect(learned.origin == .auto_diff)

  let activeTerms = try await db.terms()
  let pass1 = Pass1(activeTerms, scope: .CHAT)
  #expect(pass1.apply("林嘉木下午也来开会").text == "林珈沐下午也来开会")
  #expect(pass1.apply("嘉木刚发了消息").text == "珈沐刚发了消息")
}
