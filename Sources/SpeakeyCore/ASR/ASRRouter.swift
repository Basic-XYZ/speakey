import Foundation

public struct ASRRouter: ASRProvider {
  public static let byteLimit = 90 * 16000 * 2
  let primary: any ASRProvider
  let automatic: Bool
  let local: (any ASRProvider)?
  let takeover: @Sendable () async -> Void
  public init(
    _ primary: any ASRProvider, automatic: Bool, local: (any ASRProvider)? = nil,
    takeover: @escaping @Sendable () async -> Void = {}
  ) {
    self.primary = primary
    self.automatic = automatic
    self.local = local
    self.takeover = takeover
  }
  private enum Event: Sendable {
    case captured(Data)
    case recognized(String)
    case disconnected
  }
  private static func recoverable(_ error: Error) -> Bool {
    if let error = error as? URLError {
      return [
        .timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
      ].contains(error.code)
    }
    let failure = error as NSError
    return failure.domain == NSPOSIXErrorDomain
      && [
        ECONNRESET, ENETDOWN, ETIMEDOUT, ENETUNREACH, EHOSTUNREACH, ECONNREFUSED, ECONNABORTED,
        ENOTCONN, EPIPE,
      ].contains(
        Int32(failure.code))
  }
  public func transcribe(_ audio: AudioStream) async throws -> String {
    try await recognize(audio, retainPCM: false).text
  }
  public func recognize(_ audio: AudioStream, retainPCM: Bool) async throws -> (
    text: String, pcm: Data?
  ) {
    guard automatic || retainPCM else { return (try await primary.transcribe(audio), nil) }
    let (live, sink) = AudioStream.makeStream()
    return try await withThrowingTaskGroup(of: Event.self) { tasks in
      defer {
        tasks.cancelAll()
        sink.finish()
      }
      // Only this child owns the microphone iterator. A cloud failure cannot cancel capture.
      tasks.addTask {
        var buffer = Data()
        buffer.reserveCapacity(Self.byteLimit)
        do {
          for try await part in audio {
            try Task.checkCancellation()
            let chunk = part.prefix(Self.byteLimit - buffer.count)
            if !chunk.isEmpty {
              buffer.append(chunk)
              sink.yield(chunk)
            }
            if buffer.count == Self.byteLimit { break }
          }
          try Task.checkCancellation()
          sink.finish()
          return .captured(buffer)
        } catch {
          sink.finish(throwing: error)
          throw error
        }
      }
      tasks.addTask {
        do { return .recognized(try await primary.transcribe(live)) } catch {
          try Task.checkCancellation()
          guard automatic, Self.recoverable(error) else { throw error }
          sink.finish()
          return .disconnected
        }
      }
      var recording: Data?
      var disconnected = false
      var transcript: String?
      while let event = try await tasks.next() {
        switch event {
        case .recognized(let result):
          if !retainPCM { return (result, nil) }
          transcript = result
        case .captured(let data): recording = data
        case .disconnected:
          guard local != nil else { throw SpeechError.offline }
          disconnected = true
          await takeover()
        }
        if let transcript, let recording { return (transcript, recording) }
        if disconnected, let recording, let local {
          try Task.checkCancellation()
          let replay = AudioStream { stream in
            stream.yield(recording)
            stream.finish()
          }
          return (try await local.transcribe(replay), retainPCM ? recording : nil)
        }
      }
      throw CancellationError()
    }
  }
}
