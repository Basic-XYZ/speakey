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
    case .denied: "请允许麦克风访问"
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
extension StreamingProvider {
  static var socketSession: URLSession { .shared }

  public func transcribe(_ audio: AudioStream) async throws -> String {
    let socket = Self.socketSession.webSocketTask(with: try request())
    socket.resume()
    defer { socket.cancel(with: .normalClosure, reason: nil) }
    return try await withThrowingTaskGroup(of: String?.self) { group in
      group.addTask {
        try await Task.sleep(for: .seconds(10))
        // Cancel in defer only after the timeout wins, so a socket cancellation cannot mask it.
        throw URLError(.timedOut)
      }
      group.addTask {
        try await begin(socket)
        return nil
      }
      defer {
        group.cancelAll()
        socket.cancel()
      }
      _ = try await group.next()
      group.cancelAll()
      return try await withThrowingTaskGroup(of: String?.self) { tasks in
        defer {
          tasks.cancelAll()
          socket.cancel()
        }
        tasks.addTask { try await receive(socket) }
        tasks.addTask {
          var buffer = Data()
          for try await chunk in audio {
            try Task.checkCancellation()
            buffer.append(chunk)
            while buffer.count >= 3200 {
              try await send(socket, Data(buffer.prefix(3200)))
              buffer.removeFirst(3200)
            }
          }
          if !buffer.isEmpty { try await send(socket, buffer) }
          try await finish(socket)
          try await Task.sleep(for: .seconds(12))
          throw URLError(.timedOut)
        }
        guard let result = try await tasks.next() ?? nil, !result.isEmpty else {
          throw SpeechError.silence
        }
        return result
      }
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
