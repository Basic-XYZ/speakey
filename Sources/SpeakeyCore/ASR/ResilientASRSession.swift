import Foundation
import os

/// Thread-safe live streaming draft snapshot used to launch speculative polish at `t = 0ms` on stop.
public final class LiveDraftTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var committedSegments: [String] = []
  private var currentSegment: String = ""
  private var currentIsDefinite = false
  private var onUpdate: (@Sendable (String) -> Void)?

  public init() {}

  public var fullDraft: String {
    lock.lock()
    defer { lock.unlock() }
    return combinedLocked()
  }

  public var hasDefiniteLatest: Bool {
    lock.lock()
    defer { lock.unlock() }
    return currentIsDefinite && !combinedLocked().isEmpty
  }

  public func setUpdateObserver(_ observer: (@Sendable (String) -> Void)?) {
    lock.lock()
    onUpdate = observer
    lock.unlock()
  }

  public func updateCurrent(_ text: String, isDefinite: Bool) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    lock.lock()
    currentSegment = trimmed
    currentIsDefinite = isDefinite
    let combined = combinedLocked()
    let observer = onUpdate
    lock.unlock()
    observer?(combined)
  }

  @discardableResult
  public func commitCurrent(_ finalSegmentText: String? = nil) -> String {
    lock.lock()
    let segment = (finalSegmentText ?? currentSegment).trimmingCharacters(in: .whitespacesAndNewlines)
    if !segment.isEmpty {
      committedSegments.append(segment)
    }
    currentSegment = ""
    currentIsDefinite = false
    let combined = combinedLocked()
    lock.unlock()
    return combined
  }

  public func committedOnly() -> String {
    lock.lock()
    defer { lock.unlock() }
    return committedSegments.joined()
  }

  private func combinedLocked() -> String {
    if currentSegment.isEmpty { return committedSegments.joined() }
    return committedSegments.joined() + currentSegment
  }
}

public enum ResilientDictationOutcome: Sendable, Equatable {
  /// Full transcript recognized (either via streaming cloud, cloud tail-recovery, or chunked local offline ASR).
  case completed(text: String, usedLocal: Bool, recoveredFromDrop: Bool)
  /// Complete audio is safely preserved on disk even though both cloud and local ASR were unavailable.
  case preservedAudio(partialText: String, artifact: VaultArtifact, reason: String)
}

/// Long-form, zero-loss streaming ASR orchestrator:
/// - Supports up to 10-minute continuous dictation by proactively rotating cloud WebSocket segments
///   every `segmentMaxBytes` (default 140s) before server-side session limits expire.
/// - Survives mid-speech Wi-Fi drops: locks any already-recognized text, attempts seamless reconnects,
///   and NEVER cancels microphone capture (the `StreamingAudioVault` keeps writing 100% of audio to disk).
/// - On stop, executes a 4-tier recovery chain:
///   1) Completed streaming transcript with a bounded wait for the final response
///   2) Post-stop cloud replay of only the untranscribed tail read from disk (for brief transient blips)
///   3) Chunked local offline ASR fallback (45s chunks) if `automatic` offline takeover is enabled
///   4) Safe `.preservedAudio` fallback keeping the complete WAV + partial draft for one-click retry!
public struct ResilientASRSession: Sendable {
  private static let log = Logger(subsystem: "app.speakey.mac", category: "ResilientASR")
  public static let defaultSegmentMaxBytes = 140 * 16_000 * 2
  public static let maxMidSpeechReconnects = 3

  public let makeCloudProvider: @Sendable (@escaping @Sendable (String, Bool) -> Void) throws -> any ASRProvider
  public let automaticOffline: Bool
  public let localProvider: LocalOfflineASRProvider?
  public let onOfflineTakeover: @Sendable () async -> Void
  public let onNetworkDegraded: @Sendable (String) async -> Void
  private let drainTimeout: Duration
  public let segmentMaxBytes: Int
  public let draftTracker: LiveDraftTracker

  public init(
    makeCloudProvider: @escaping @Sendable (@escaping @Sendable (String, Bool) -> Void) throws -> any ASRProvider,
    automaticOffline: Bool,
    localProvider: LocalOfflineASRProvider? = nil,
    draftTracker: LiveDraftTracker = LiveDraftTracker(),
    segmentMaxBytes: Int = defaultSegmentMaxBytes,
    drainTimeout: Duration = .seconds(3),
    onOfflineTakeover: @escaping @Sendable () async -> Void = {},
    onNetworkDegraded: @escaping @Sendable (String) async -> Void = { _ in }
  ) {
    self.makeCloudProvider = makeCloudProvider
    self.automaticOffline = automaticOffline
    self.localProvider = localProvider
    self.draftTracker = draftTracker
    self.drainTimeout = drainTimeout
    self.segmentMaxBytes = max(32_000, segmentMaxBytes)
    self.onOfflineTakeover = onOfflineTakeover
    self.onNetworkDegraded = onNetworkDegraded
  }

  public static func isRecoverableNetworkError(_ error: Error) -> Bool {
    if let err = error as? URLError {
      return [
        .timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
        .secureConnectionFailed, .cannotLoadFromNetwork,
      ].contains(err.code)
    }
    let ns = error as NSError
    if ns.domain == NSPOSIXErrorDomain {
      return [
        ECONNRESET, ENETDOWN, ETIMEDOUT, ENETUNREACH, EHOSTUNREACH,
        ECONNREFUSED, ECONNABORTED, ENOTCONN, EPIPE,
      ].contains(Int32(ns.code))
    }
    if error is SeedServerError { return true }
    return false
  }

  /// Runs continuous live recognition while `audio` is streaming, then finalizes `vault` and applies
  /// the 4-tier recovery chain so no spoken words are ever lost.
  public func run(
    audio: AudioStream,
    vault: StreamingAudioVault?,
    retainOnSuccess: Bool
  ) async throws -> (outcome: ResilientDictationOutcome, artifact: VaultArtifact?) {
    var segmentSink: AudioStream.Continuation?
    var segmentTask: Task<String, Error>?
    var segmentStartByte = 0
    var segmentBytesSent = 0
    var totalBytesSeen = 0
    var untranscribedFromByte: Int?
    var reconnectCount = 0
    var streamOffline = false
    var hadDrop = false
    var lastCloudError: Error?

    func openSegment(atByte offset: Int) throws {
      let tracker = draftTracker
      let provider = try makeCloudProvider { text, isDefinite in
        tracker.updateCurrent(text, isDefinite: isDefinite)
      }
      let (segStream, sink) = AudioStream.makeStream(bufferingPolicy: .bufferingOldest(600))
      segmentSink = sink
      segmentStartByte = offset
      segmentBytesSent = 0
      segmentTask = Task { try await provider.transcribe(segStream) }
    }

    func finishCurrentSegment(graceful: Bool) async {
      segmentSink?.finish()
      segmentSink = nil
      guard let task = segmentTask else { return }
      segmentTask = nil
      do {
        let text = try await DictationDeadline.value(of: task, within: drainTimeout)
        _ = draftTracker.commitCurrent(text)
      } catch is CancellationError {
        _ = draftTracker.commitCurrent()
      } catch SpeechError.silence {
        // Silent segment (e.g. pause before rotation) is harmless.
        _ = draftTracker.commitCurrent()
      } catch {
        hadDrop = true
        lastCloudError = error
        let hadPartial = !draftTracker.fullDraft.isEmpty
        if hadPartial {
          _ = draftTracker.commitCurrent()
        }
        // Mark audio from this failed segment's start (or current point if partial landed) for post-stop recovery.
        if untranscribedFromByte == nil {
          untranscribedFromByte = hadPartial ? totalBytesSeen : segmentStartByte
        }
        if !graceful {
          Self.log.warning("segment error code=\((error as NSError).code, privacy: .public)")
        }
      }
    }

    do {
      try openSegment(atByte: 0)
    } catch {
      lastCloudError = error
      streamOffline = true
      hadDrop = true
      untranscribedFromByte = 0
      if !(error is SpeechError) || (error as? SpeechError) == .credentials {
        await onNetworkDegraded("云端暂不可用，录音已实时本地保全")
      }
    }

    // Drain the microphone stream completely until user stops speaking or hits 600s vault ceiling.
    do {
      for try await chunk in audio {
        try Task.checkCancellation()
        guard !chunk.isEmpty else { continue }
        let usable = min(chunk.count, StreamingAudioVault.maxPCMBytes - totalBytesSeen)
        guard usable > 0 else { break }
        let slice = usable == chunk.count ? chunk : Data(chunk.prefix(usable))
        totalBytesSeen += slice.count

        if streamOffline { continue }

        // Proactive 140s rotation: rotate seamlessly before server-side session timeout!
        if segmentBytesSent >= segmentMaxBytes {
          Self.log.info("proactive segment rotation at bytes=\(totalBytesSeen)")
          await finishCurrentSegment(graceful: true)
          do {
            try openSegment(atByte: totalBytesSeen)
          } catch {
            lastCloudError = error
            streamOffline = true
            hadDrop = true
            if untranscribedFromByte == nil { untranscribedFromByte = totalBytesSeen }
            await onNetworkDegraded("云端续接波动，录音持续本地保全中")
            continue
          }
        }

        // Check if current cloud segment already died mid-speech.
        if let sink = segmentSink {
          let yieldResult = sink.yield(slice)
          if case .terminated = yieldResult {
            await finishCurrentSegment(graceful: false)
            if reconnectCount < Self.maxMidSpeechReconnects {
              reconnectCount += 1
              let backoffMs = reconnectCount == 1 ? 0 : (reconnectCount == 2 ? 250 : 600)
              if backoffMs > 0 { try? await Task.sleep(for: .milliseconds(backoffMs)) }
              do {
                try openSegment(atByte: totalBytesSeen)
                _ = segmentSink?.yield(slice)
                segmentBytesSent += slice.count
                Self.log.info("mid-speech reconnect #\(reconnectCount) succeeded at bytes=\(totalBytesSeen)")
              } catch {
                lastCloudError = error
                streamOffline = true
                hadDrop = true
                if untranscribedFromByte == nil { untranscribedFromByte = totalBytesSeen }
                await onNetworkDegraded("网络中断，录音已实时本地保全，可继续说完")
              }
            } else {
              streamOffline = true
              hadDrop = true
              if untranscribedFromByte == nil { untranscribedFromByte = totalBytesSeen }
              await onNetworkDegraded("网络持续中断，录音已实时本地保全，可继续说完")
            }
          } else {
            segmentBytesSent += slice.count
          }
        }
      }
    } catch is CancellationError {
      segmentSink?.finish()
      segmentTask?.cancel()
      _ = vault?.finalize(discard: true)
      throw CancellationError()
    } catch {
      segmentSink?.finish()
      segmentTask?.cancel()
      _ = vault?.finalize(discard: false)
      throw error
    }

    // Finalize the active cloud segment & seal the disk vault so complete WAV is ready for recovery.
    await finishCurrentSegment(graceful: true)
    try Task.checkCancellation()
    let committed = draftTracker.fullDraft.trimmingCharacters(in: .whitespacesAndNewlines)

    // Tier 1: Streaming finished cleanly with no untranscribed gap!
    if untranscribedFromByte == nil, !committed.isEmpty {
      let artifact = vault?.finalize(discard: !retainOnSuccess)
      return (.completed(text: committed, usedLocal: false, recoveredFromDrop: hadDrop), artifact)
    }

    // Seal vault to disk (never discard when there is a recovery need!).
    let artifact = vault?.finalize(discard: false)

    // Second-pass office whisper rescue: when streaming cloud VAD returned empty without any network drop,
    // check if the vault captured genuine low-SNR whisper modulation and replay peak-normalized PCM once.
    if untranscribedFromByte == nil, committed.isEmpty, lastCloudError == nil {
      if let artifact,
        let rawPCM = try? StreamingAudioVault.readPCM(from: artifact.url, byteOffset: 0),
        let boostedPCM = WhisperSpeechConditioner.secondPassWhisperBoost(pcm: rawPCM)
      {
        guard let rescued = await replayCloudChunked(pcm: boostedPCM, minimumSeconds: 3) else {
          try Task.checkCancellation()
          return (.preservedAudio(partialText: "", artifact: artifact, reason: "气声复识未完成"), artifact)
        }
        let cleaned = rescued.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
          Self.log.info("second-pass whisper rescue succeeded")
          if !retainOnSuccess {
            try? FileManager.default.removeItem(at: artifact.url)
            return (.completed(text: cleaned, usedLocal: false, recoveredFromDrop: false), nil)
          }
          return (.completed(text: cleaned, usedLocal: false, recoveredFromDrop: false), artifact)
        }
      }
      try Task.checkCancellation()
      // Healthy connection + zero audible speech: discard empty/silent recording and report silence cleanly.
      if let artifact { try? FileManager.default.removeItem(at: artifact.url) }
      throw SpeechError.silence
    }

    try Task.checkCancellation()
    // A stalled socket already spent the drain budget. Avoid a second full wait on the same service.
    // Tier 2: Fast post-stop cloud replay of ONLY the untranscribed tail from disk!
    if let artifact, let gapStart = untranscribedFromByte,
      let tailPCM = try? StreamingAudioVault.readPCM(from: artifact.url, byteOffset: gapStart),
      tailPCM.count >= 6400,
      (lastCloudError as? URLError)?.code != .timedOut,
      lastCloudError.map(Self.isRecoverableNetworkError) ?? true
    {
      if let recoveredTail = await replayCloudChunked(pcm: tailPCM, minimumSeconds: 3) {
        let merged = (committed + recoveredTail).trimmingCharacters(in: .whitespacesAndNewlines)
        if !merged.isEmpty {
          if !retainOnSuccess {
            try? FileManager.default.removeItem(at: artifact.url)
            return (.completed(text: merged, usedLocal: false, recoveredFromDrop: true), nil)
          }
          return (.completed(text: merged, usedLocal: false, recoveredFromDrop: true), artifact)
        }
      }
    }

    try Task.checkCancellation()
    // Tier 3: Automatic local offline chunked ASR fallback (reads from disk vault, 45s chunks).
    if automaticOffline, let local = localProvider, let artifact {
      let gapStart = untranscribedFromByte ?? 0
      if let fallbackPCM = try? StreamingAudioVault.readPCM(from: artifact.url, byteOffset: gapStart),
        fallbackPCM.count >= 3200
      {
        await onOfflineTakeover()
        do {
          let offlineText = try await DictationDeadline.value(
            of: Task { try await local.transcribePCM(fallbackPCM) },
            within: .seconds(max(5, fallbackPCM.count / 64_000)))
          let merged = (committed + offlineText).trimmingCharacters(in: .whitespacesAndNewlines)
          if !merged.isEmpty {
            if !retainOnSuccess {
              try? FileManager.default.removeItem(at: artifact.url)
              return (.completed(text: merged, usedLocal: true, recoveredFromDrop: true), nil)
            }
            return (.completed(text: merged, usedLocal: true, recoveredFromDrop: true), artifact)
          }
        } catch {
          Self.log.warning("offline fallback failed code=\((error as NSError).code, privacy: .public)")
          lastCloudError = error
        }
      }
    }

    try Task.checkCancellation()
    // If we at least captured substantial partial text and no disk artifact exists, return what we have.
    if !committed.isEmpty && artifact == nil {
      return (.completed(text: committed, usedLocal: false, recoveredFromDrop: true), nil)
    }

    // Tier 4: Zero-loss vault preservation — NEVER discard the user's speech!
    if let artifact {
      let reason = lastCloudError?.localizedDescription ?? "网络异常，未能完成云端识别"
      return (.preservedAudio(partialText: committed, artifact: artifact, reason: reason), artifact)
    }

    throw lastCloudError ?? SpeechError.silence
  }

  /// Replays stored PCM through the cloud provider in `segmentMaxBytes` chunks (used for tail recovery & retry).
  public func replayCloudChunked(pcm: Data) async -> String? {
    await replayCloudChunked(pcm: pcm, minimumSeconds: 12)
  }

  private func replayCloudChunked(pcm: Data, minimumSeconds: Int) async -> String? {
    guard !pcm.isEmpty else { return nil }
    var pieces: [String] = []
    var offset = 0
    while offset < pcm.count {
      if Task.isCancelled { return nil }
      let end = min(pcm.count, offset + segmentMaxBytes)
      let chunk = Data(pcm[offset..<end])
      offset = end
      do {
        let provider = try makeCloudProvider { _, _ in }
        let stream = AudioStream { sink in
          for i in stride(from: 0, to: chunk.count, by: 6400) {
            let subEnd = min(chunk.count, i + 6400)
            sink.yield(Data(chunk[i..<subEnd]))
          }
          sink.finish()
        }
        let text = try await DictationDeadline.value(
          of: Task { try await provider.transcribe(stream) },
          within: .seconds(max(minimumSeconds, chunk.count / 96_000)))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { pieces.append(trimmed) }
      } catch SpeechError.silence {
        continue
      } catch {
        return nil
      }
    }
    let joined = pieces.joined()
    return joined.isEmpty ? nil : joined
  }
}
