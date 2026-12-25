import Foundation

public typealias AudioStream = AsyncThrowingStream<Data, Error>
typealias Socket = URLSessionWebSocketTask
typealias JSON = [String: Any]
func json(_ object: JSON) throws -> String {
  String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}
func object(_ data: Data) throws -> JSON {
  guard let value = try JSONSerialization.jsonObject(with: data) as? JSON else {
    throw SpeechError.invalid
  }
  return value
}
public enum SpeechError: LocalizedError {
  case invalid, credentials, offline, silence, denied
  public var errorDescription: String? {
    switch self {
    case .invalid: "引擎响应异常，请检查模型和配置"
    case .credentials: "请先在引擎页配置凭据"
    case .offline: "端侧识别不可用，请检查语音识别权限和本机中文语音资源"
    case .silence: "没有识别到语音"
    case .denied: "请在系统设置 → 隐私与安全性 → 麦克风中允许 Speakey"
    }
  }
}
public protocol ASRProvider: Sendable {
  func transcribe(_ audio: AudioStream) async throws -> String
}
protocol StreamingProvider: ASRProvider {
  static var socketSession: URLSession { get }
  func request() throws -> URLRequest
  func begin(_ socket: Socket) async throws
  func send(_ socket: Socket, _ data: Data) async throws
  func finish(_ socket: Socket) async throws
  func receive(_ socket: Socket) async throws -> String
}
// Cancel the underlying socket before waiting for a blocked send to leave its task group.
func streamingDeadline(
  _ limit: Duration, cancel: @escaping @Sendable () -> Void = {},
  operation: @escaping @Sendable () async throws -> Void
) async throws {
  try await withThrowingTaskGroup(of: Void.self) { group in
    group.addTask { try await operation() }
    group.addTask {
      try await Task.sleep(for: limit)
      throw URLError(.timedOut)
    }
    defer { group.cancelAll() }
    do { _ = try await group.next() } catch {
      cancel()
      throw error
    }
  }
}

extension StreamingProvider {
  static var socketSession: URLSession { .shared }

  /// 60ms fast-start packet size (`1920 B`) for the first 3 frames to shave first-word latency,
  /// then 100ms steady bidirectional cadence (`3200 B`).
  static var fastStartPacketCount: Int { 3 }
  static var fastStartPacketBytes: Int { 1920 }
  static var steadyPacketBytes: Int { 3200 }

  public func transcribe(_ audio: AudioStream) async throws -> String {
    let socket = Self.socketSession.webSocketTask(with: try request())
    socket.resume()
    defer { socket.cancel(with: .normalClosure, reason: nil) }
    let cancel: @Sendable () -> Void = { socket.cancel() }
    return try await withTaskCancellationHandler {
      try await streamingDeadline(.seconds(8), cancel: cancel) { try await begin(socket) }
      return try await withThrowingTaskGroup(of: String?.self) { tasks in
        defer {
          tasks.cancelAll()
          socket.cancel()
        }
        tasks.addTask { try await receive(socket) }
        tasks.addTask {
          var buffer = Data()
          var sentCount = 0
          for try await chunk in audio {
            try Task.checkCancellation()
            buffer.append(chunk)
            while true {
              let packetBytes =
                sentCount < Self.fastStartPacketCount
                ? Self.fastStartPacketBytes : Self.steadyPacketBytes
              guard buffer.count >= packetBytes else { break }
              let frame = Data(buffer.prefix(packetBytes))
              try await streamingDeadline(.seconds(8), cancel: cancel) {
                try await send(socket, frame)
              }
              buffer.removeFirst(packetBytes)
              sentCount += 1
            }
          }
          let tail = buffer
          try await streamingDeadline(.seconds(8), cancel: cancel) {
            if !tail.isEmpty { try await send(socket, tail) }
            try await finish(socket)
          }
          try await Task.sleep(for: .seconds(12))
          throw URLError(.timedOut)
        }
        guard let result = try await tasks.next() ?? nil, !result.isEmpty else {
          throw SpeechError.silence
        }
        return result
      }
    } onCancel: {
      cancel()
    }
  }
}
extension ASRProvider {
  public func probe() async throws -> Int {
    let time = Date()
    let input = AudioStream { sink in
      sink.yield(Data(repeating: 0, count: 6400))
      sink.finish()
    }
    do { _ = try await transcribe(input) } catch SpeechError.silence {
      return Int(-time.timeIntervalSinceNow * 1000)
    }
    return Int(-time.timeIntervalSinceNow * 1000)
  }
}
