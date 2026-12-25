import AVFoundation
import Foundation
import Speech

public enum LocalMode: String, Sendable {
  case apple = "LOCAL · Apple 端侧"
  case qwen = "LOCAL · Qwen3-ASR"
  case paraformer = "LOCAL · Paraformer"
  case whisper = "LOCAL · Whisper"
  case senseVoice = "LOCAL · SenseVoice"
}
public struct LocalOfflineASRProvider: ASRProvider {
  let model: ModelMeta?
  let adapter: URL?
  let notify: @Sendable (LocalMode) async -> Void
  let apple: @Sendable (Data) async throws -> String
  public init(
    model: ModelMeta?, adapter: URL?,
    notify: @escaping @Sendable (LocalMode) async -> Void = { _ in }
  ) {
    self.init(model: model, adapter: adapter, notify: notify, apple: Self.recognize)
  }
  init(
    model: ModelMeta?, adapter: URL?,
    notify: @escaping @Sendable (LocalMode) async -> Void = { _ in },
    apple: @escaping @Sendable (Data) async throws -> String
  ) {
    self.model = model
    self.adapter = adapter
    self.notify = notify
    self.apple = apple
  }
  public var preferred: LocalMode {
    guard let model, let adapter, adapter.isFileURL,
      FileManager.default.isExecutableFile(atPath: adapter.path),
      model.id.files.allSatisfy({
        FileManager.default.isReadableFile(atPath: model.directory.appending(path: $0.name).path)
      })
    else { return .apple }
    switch model.id {
    case .senseVoice: return .senseVoice
    case .qwen: return .qwen
    case .paraformer: return .paraformer
    case .whisper: return .whisper
    }
  }
  /// Maximum single-chunk PCM duration (`45 s = 1,440,000 B`) fed into offline engines so multi-minute
  /// long-form recordings never hit Apple Speech's ~60s limit or external adapter memory/timeout caps.
  public static let offlineChunkBytes = 45 * 16_000 * 2

  public func transcribePCM(_ pcm: Data) async throws -> String {
    guard !pcm.isEmpty, pcm.count % 2 == 0 else { throw SpeechError.silence }
    let mode = preferred
    await notify(mode)
    if pcm.count <= Self.offlineChunkBytes {
      return try await recognizeSingleChunk(pcm, mode: mode)
    }
    var parts: [String] = []
    var offset = 0
    while offset < pcm.count {
      try Task.checkCancellation()
      let end = min(pcm.count, offset + Self.offlineChunkBytes)
      let chunk = Data(pcm[offset..<end])
      offset = end
      do {
        let piece = try await recognizeSingleChunk(chunk, mode: mode)
        if !piece.isEmpty { parts.append(piece) }
      } catch SpeechError.silence {
        continue
      }
    }
    let joined = parts.joined()
    guard !joined.isEmpty else { throw SpeechError.silence }
    return joined
  }

  private func recognizeSingleChunk(_ pcm: Data, mode: LocalMode) async throws -> String {
    if mode != .apple, let model, let adapter {
      do { return try await Self.run(adapter, model.directory, pcm) } catch {
        try Task.checkCancellation()
        await notify(.apple)
      }
    }
    return try await apple(pcm)
  }

  public func transcribe(_ audio: AudioStream) async throws -> String {
    let mode = preferred
    await notify(mode)
    var pcm = Data()
    for try await chunk in audio {
      try Task.checkCancellation()
      let bytes = chunk.prefix(ASRRouter.byteLimit - pcm.count)
      if pcm.isEmpty { pcm = bytes } else { pcm.append(bytes) }
      if pcm.count >= ASRRouter.byteLimit { break }
    }
    try Task.checkCancellation()
    guard !pcm.isEmpty, pcm.count % 2 == 0 else { throw SpeechError.silence }
    return try await recognizeSingleChunk(pcm, mode: mode)
  }
  // The selected executable receives the verified model directory as its sole argument,
  // signed 16-bit LE PCM on stdin, and returns only the transcript on stdout.
  private static func run(_ executable: URL, _ directory: URL, _ data: Data) async throws -> String
  {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    process.executableURL = executable
    process.arguments = [directory.path]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.environment = ["PATH": "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"]
    // An adapter may reject its model and close stdin before the recording is written.
    guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
      throw SpeechError.offline
    }
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    return try await withThrowingTaskGroup(of: String?.self) { group in
      defer {
        group.cancelAll()
        if process.isRunning { process.terminate() }
      }
      group.addTask {
        defer { try? input.fileHandleForWriting.close() }
        try input.fileHandleForWriting.write(contentsOf: data)
        return nil
      }
      group.addTask {
        var bytes = Data()
        while let part = try output.fileHandleForReading.read(upToCount: 8192), !part.isEmpty {
          guard bytes.count + part.count <= 65536 else { throw SpeechError.invalid }
          bytes.append(part)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
          let text = String(data: bytes, encoding: .utf8)?.trimmingCharacters(
            in: .whitespacesAndNewlines), !text.isEmpty
        else { throw SpeechError.invalid }
        return text
      }
      group.addTask {
        try await Task.sleep(for: .seconds(45))
        throw URLError(.timedOut)
      }
      for try await entry in group { if let entry { return entry } }
      throw SpeechError.invalid
    }
  }
  private static func recognize(_ data: Data) async throws -> String {
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
      recognizer.supportsOnDeviceRecognition
    else { throw SpeechError.offline }
    let status = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
    guard status == .authorized, recognizer.isAvailable else { throw SpeechError.offline }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = false
    guard
      let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)
    else { throw SpeechError.invalid }
    let (events, signal) = AsyncThrowingStream<String, Error>.makeStream()
    let task = recognizer.recognitionTask(with: request) { result, error in
      if let result, result.isFinal {
        signal.yield(result.bestTranscription.formattedString)
        signal.finish()
      } else if error != nil {
        signal.finish(throwing: SpeechError.offline)
      }
    }
    defer {
      task.cancel()
      signal.finish()
    }
    for i in stride(from: 0, to: data.count, by: 3200) {
      try Task.checkCancellation()
      let size = min(3200, data.count - i)
      guard
        let buffer = AVAudioPCMBuffer(
          pcmFormat: format, frameCapacity: AVAudioFrameCount(size / 2)),
        let channel = buffer.int16ChannelData?[0]
      else { throw SpeechError.invalid }
      buffer.frameLength = buffer.frameCapacity
      data.copyBytes(
        to: UnsafeMutableRawBufferPointer(start: channel, count: size), from: i..<i + size)
      request.append(buffer)
    }
    request.endAudio()
    return try await withThrowingTaskGroup(of: String.self) { group in
      defer { group.cancelAll() }
      group.addTask {
        try await Task.sleep(for: .seconds(60))
        throw URLError(.timedOut)
      }
      group.addTask {
        for try await text in events where !text.isEmpty { return text }
        throw SpeechError.silence
      }
      guard let result = try await group.next() else { throw SpeechError.silence }
      return result
    }
  }
}
