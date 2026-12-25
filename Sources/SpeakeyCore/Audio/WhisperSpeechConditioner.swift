import Foundation

/// Office-desk whisper speech conditioner (`16 kHz` mono `Int16` PCM):
/// 1. 1st-order `85 Hz` high-pass filter strips HVAC / fan / desk rumble before energy detection or gain.
/// 2. Adaptive noise-floor tracker + high-frequency pre-emphasis ratio distinguishes unvoiced whisper airflow
///    (`1.2–6.5 kHz`, `-58 ~ -30 dBFS`) from stationary room hum, holding a `220 ms` hangover so syllables stay intact.
/// 3. Lifts quiet/whispered speech smoothly toward `-26 dBFS` (up to `14×` / `+22.9 dB`) with sample-interpolated
///    gain and soft-knee peak limiting (`±0.82` knee), while staying `1.0×` transparent on normal-volume speech
///    and `1.0×` quiet during dead-air pauses (zero background hiss pumping).
public struct WhisperSpeechConditioner: Sendable {
  public struct FrameReport: Sendable, Equatable {
    public let postFilterRMS: Float
    public let appliedGain: Float
    public let isSpeechOrWhisper: Bool
    public let isWhisperBoosted: Bool
  }

  /// 1st-order 85 Hz HPF coefficient at 16 kHz: `1 / (1 + 2π * 85 / 16000) ≈ 0.9677`.
  private static let hpfAlpha: Float = 0.9677
  private static let hangoverSamples = 3520  // 220 ms @ 16 kHz
  private static let normalSpeechRMS: Float = 0.036  // ~ -28.9 dBFS (1.0x pass-through above this)
  private static let targetWhisperRMS: Float = 0.048  // ~ -26.4 dBFS
  public static let maxRealtimeGain: Float = 14.0  // +22.9 dB ceiling

  private var prevInput: Float = 0
  private var prevHPF: Float = 0
  private var noiseFloorRMS: Float = 0.00045
  private var currentGain: Float = 1.0
  private var hangoverRemaining = 0

  public private(set) var detectedSpeechFrames = 0
  public private(set) var detectedWhisperFrames = 0

  public init() {}

  public var hasWhisperOrSpeech: Bool {
    detectedSpeechFrames > 0 || detectedWhisperFrames > 0
  }

  public mutating func processInPlace(
    _ samples: UnsafeMutablePointer<Int16>,
    count: Int
  ) -> FrameReport {
    guard count > 0 else {
      return FrameReport(
        postFilterRMS: 0, appliedGain: currentGain, isSpeechOrWhisper: false,
        isWhisperBoosted: false)
    }

    // Pass 1: 85 Hz high-pass rumble removal (written back if gain == 1, or scaled in Pass 2) + spectral metrics.
    var sumSq: Float = 0
    var diffSq: Float = 0
    var xPrev = prevInput
    var yPrev = prevHPF

    // Stack/small scratch to avoid second-pass quantization loss before gain scaling.
    var filtered = [Float](repeating: 0, count: count)
    for i in 0..<count {
      let x = Float(samples[i]) / 32768.0
      let y = Self.hpfAlpha * (yPrev + x - xPrev)
      let diff = y - yPrev
      xPrev = x
      yPrev = y
      filtered[i] = y
      sumSq += y * y
      diffSq += diff * diff
    }
    prevInput = xPrev
    prevHPF = yPrev

    let rms = sqrt(sumSq / Float(count))
    let hfRMS = sqrt(diffSq / Float(count))
    let hfRatio = hfRMS / max(rms, 1e-6)

    // Voiced speech OR unvoiced whisper (unvoiced airflow concentrates energy above 1.2 kHz -> high hfRatio).
    let voicedActive = rms >= max(0.0032, noiseFloorRMS * 2.6)
    let whisperActive =
      !voicedActive
      && rms >= max(0.00042, noiseFloorRMS * 1.75)
      && hfRatio >= 0.42

    if voicedActive {
      detectedSpeechFrames += 1
      hangoverRemaining = Self.hangoverSamples
    } else if whisperActive {
      detectedWhisperFrames += 1
      hangoverRemaining = Self.hangoverSamples
    } else if hangoverRemaining > 0 {
      hangoverRemaining = max(0, hangoverRemaining - count)
    } else {
      // Adapt ambient noise floor only during confirmed non-speech frames.
      let rate: Float = rms < noiseFloorRMS ? 0.22 : 0.015
      noiseFloorRMS = min(0.0030, max(0.00012, noiseFloorRMS + rate * (rms - noiseFloorRMS)))
    }

    let inEnvelope = voicedActive || whisperActive || hangoverRemaining > 0
    let desiredGain: Float
    if !inEnvelope || rms >= Self.normalSpeechRMS {
      desiredGain = 1.0
    } else if rms >= 0.00035 {
      // Smooth knee near normalSpeechRMS so gain converges cleanly to 1.0x as voice gets louder.
      let rawBoost = min(Self.maxRealtimeGain, max(1.0, Self.targetWhisperRMS / rms))
      let blend = min(1.0, max(0.0, (Self.normalSpeechRMS - rms) / (Self.normalSpeechRMS - 0.014)))
      desiredGain = 1.0 + (rawBoost - 1.0) * blend
    } else {
      // Inside inter-syllable hangover dip: hold gentle residual gain without surging on silence.
      desiredGain = min(currentGain, 2.5)
    }

    // Fast attack (~12 ms) for whisper consonant onsets / loud-burst pullback; smooth release (~180 ms).
    let frameSec = Float(count) / 16_000.0
    let tau: Float =
      (desiredGain > currentGain && inEnvelope)
      ? 0.014
      : (rms >= Self.normalSpeechRMS ? 0.008 : 0.180)
    let coeff = 1.0 - exp(-frameSec / max(0.002, tau))
    let startGain = currentGain
    let endGain = startGain + coeff * (desiredGain - startGain)
    currentGain = endGain

    let invCount = 1.0 / Float(count)
    for i in 0..<count {
      let g = startGain + (endGain - startGain) * (Float(i + 1) * invCount)
      let scaled = Self.softLimit(filtered[i] * g)
      let clamped = max(-1.0, min(0.999969, scaled))
      samples[i] = Int16(clamped * 32767.0)
    }

    return FrameReport(
      postFilterRMS: min(1.0, rms * endGain),
      appliedGain: endGain,
      isSpeechOrWhisper: inEnvelope,
      isWhisperBoosted: inEnvelope && endGain > 1.35
    )
  }

  /// Offline second-pass utterance normalizer for ultra-faint whispers that failed to trigger
  /// streaming cloud VAD on the first pass:
  /// - Returns `nil` if the buffer is pure silence/stationary room noise or already normal loudness,
  ///   preventing unnecessary cloud replays on silent taps.
  /// - Returns peak-safe normalized `16 kHz` `Int16` PCM (with `120 ms` leading/trailing comfort silence)
  ///   when genuine low-SNR whisper modulation is present.
  public static func secondPassWhisperBoost(pcm: Data) -> Data? {
    let sampleCount = pcm.count / 2
    guard sampleCount >= 5600, pcm.count.isMultiple(of: 2) else { return nil }  // >= 350 ms

    var filtered = [Float](repeating: 0, count: sampleCount)
    pcm.withUnsafeBytes { raw in
      guard let src = raw.bindMemory(to: Int16.self).baseAddress else { return }
      var xPrev: Float = 0
      var yPrev: Float = 0
      for i in 0..<sampleCount {
        let x = Float(src[i]) / 32768.0
        let y = hpfAlpha * (yPrev + x - xPrev)
        xPrev = x
        yPrev = y
        filtered[i] = y
      }
    }

    // Analyze 20 ms (320-sample) frames to separate ambient floor from whisper syllables.
    let window = 320
    var frameRMS: [Float] = []
    var frameHFRatio: [Float] = []
    frameRMS.reserveCapacity(sampleCount / window)
    frameHFRatio.reserveCapacity(sampleCount / window)

    var idx = 0
    while idx + window <= sampleCount {
      var sq: Float = 0
      var dsq: Float = 0
      var prev = idx > 0 ? filtered[idx - 1] : 0
      for j in idx..<(idx + window) {
        let v = filtered[j]
        let d = v - prev
        prev = v
        sq += v * v
        dsq += d * d
      }
      let r = sqrt(sq / Float(window))
      let hf = sqrt(dsq / Float(window))
      frameRMS.append(r)
      frameHFRatio.append(hf / max(r, 1e-6))
      idx += window
    }
    guard frameRMS.count >= 12 else { return nil }

    let sortedRMS = frameRMS.sorted()
    let floorRMS = max(0.00010, sortedRMS[max(0, sortedRMS.count / 5)])
    let p90RMS = sortedRMS[min(sortedRMS.count - 1, (sortedRMS.count * 9) / 10)]

    // Must be genuinely quiet (otherwise streaming pass already had healthy amplitude)
    // yet exhibit dynamic syllable modulation or whisper consonant energy above the floor.
    guard p90RMS >= 0.00032, p90RMS < 0.042 else { return nil }
    var activeCount = 0
    for i in 0..<frameRMS.count {
      let r = frameRMS[i]
      if r >= max(0.00036, floorRMS * 1.65) && (r >= 0.0025 || frameHFRatio[i] >= 0.38) {
        activeCount += 1
      }
    }
    guard activeCount >= 6, p90RMS >= floorRMS * 1.65 else { return nil }

    let gain = min(16.0, max(1.8, 0.068 / p90RMS))
    let padSamples = 1920  // 120 ms leading/trailing thermal comfort silence
    var out = Data(count: (padSamples * 2 + sampleCount) * 2)
    out.withUnsafeMutableBytes { raw in
      guard let dst = raw.bindMemory(to: Int16.self).baseAddress else { return }
      for i in 0..<padSamples {
        dst[i] = (i & 1) == 0 ? 1 : -1
      }
      for i in 0..<sampleCount {
        let s = softLimit(filtered[i] * gain)
        let clamped = max(-1.0, min(0.999969, s))
        dst[padSamples + i] = Int16(clamped * 32767.0)
      }
      let tailBase = padSamples + sampleCount
      for i in 0..<padSamples {
        dst[tailBase + i] = (i & 1) == 0 ? 1 : -1
      }
    }
    return out
  }

  @inline(__always)
  private static func softLimit(_ x: Float) -> Float {
    let knee: Float = 0.82
    let ax = abs(x)
    guard ax > knee else { return x }
    let compressed = knee + (0.99 - knee) * tanh((ax - knee) / (0.99 - knee))
    return x >= 0 ? compressed : -compressed
  }
}
