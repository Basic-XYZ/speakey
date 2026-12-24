import Foundation
import zlib

struct SeedServerError: LocalizedError, Equatable {
  let code: Int
  var errorDescription: String? { "火山语音识别请求失败（错误码 \(code)）" }
}

public struct VolcSeedASRClient: StreamingProvider {
  public enum Slot {
    public static let apiKey = "seed.apikey", appID = "seed.id", token = "seed.token"
  }
  private enum Auth: Sendable {
    case key(String)
    case legacy(String, String)
  }
  private let auth: Auth
  let hotwords: [String]
  static let socketSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    return URLSession(configuration: config)
  }()

  public init(apiKey: String, hotwords: [String]) {
    auth = .key(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
    self.hotwords = hotwords
  }
  public init(appID: String, token: String, hotwords: [String]) {
    auth = .legacy(
      appID.trimmingCharacters(in: .whitespacesAndNewlines),
      token.trimmingCharacters(in: .whitespacesAndNewlines))
    self.hotwords = hotwords
  }
  public init(read: (String) throws -> String?, hotwords: [String]) throws {
    func value(_ slot: String) throws -> String? {
      guard let text = try read(slot)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !text.isEmpty
      else { return nil }
      return text
    }
    if let key = try value(Slot.apiKey) {
      self.init(apiKey: key, hotwords: hotwords)
    } else {
      guard let app = try value(Slot.appID), let token = try value(Slot.token) else {
        throw SpeechError.credentials
      }
      self.init(appID: app, token: token, hotwords: hotwords)
    }
  }

  func request() throws -> URLRequest {
    var r = URLRequest(
      url: URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")!)
    r.allHTTPHeaderFields = [
      "X-Api-Resource-Id": "volc.seedasr.sauc.duration",
      "X-Api-Connect-Id": UUID().uuidString,
      "X-Api-Request-Id": UUID().uuidString,
    ]
    switch auth {
    case .key(let key):
      guard !key.isEmpty else { throw SpeechError.credentials }
      r.setValue(key, forHTTPHeaderField: "X-Api-Key")
    case .legacy(let app, let token):
      guard !app.isEmpty, !token.isEmpty else { throw SpeechError.credentials }
      r.setValue(app, forHTTPHeaderField: "X-Api-App-Key")
      r.setValue(token, forHTTPHeaderField: "X-Api-Access-Key")
    }
    return r
  }
  func payload() throws -> Data {
    var req: JSON = [
      "model_name": "bigmodel",
      "enable_itn": true,
      "enable_punc": true,
      "enable_ddc": true,
      "show_utterances": true,
      "result_type": "full",
    ]
    let trimmed = hotwords.prefix(100).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if !trimmed.isEmpty {
      req["corpus"] = ["context": try json(["hotwords": trimmed.map { ["word": $0] }])]
    }
    let body: JSON = [
      "user": ["uid": "Speakey"],
      "audio": ["format": "pcm", "codec": "raw", "rate": 16000, "bits": 16, "channel": 1],
      "request": req,
    ]
    return try JSONSerialization.data(withJSONObject: body)
  }
  func frame(_ type: UInt8, _ data: Data) -> Data {
    var size = UInt32(data.count).bigEndian
    return Data([0x11, type, type == 0x10 ? 0x10 : 0, 0]) + withUnsafeBytes(of: &size) { Data($0) }
      + data
  }
  func begin(_ socket: Socket) async throws {
    try await socket.send(.data(frame(0x10, try payload())))
  }
  func send(_ socket: Socket, _ data: Data) async throws {
    try await socket.send(.data(frame(0x20, data)))
  }
  func finish(_ socket: Socket) async throws { try await socket.send(.data(frame(0x22, Data()))) }
  static func decode(_ data: Data) throws -> (String?, Bool) {
    // Data slices can start at a nonzero index. Offsets below are relative to the packet.
    let data = Data(data)
    guard data.count >= 8, data[0] >> 4 == 1 else { throw SpeechError.invalid }
    let header = Int(data[0] & 15) * 4
    let type = data[1] >> 4
    let flags = data[1] & 15
    guard header >= 4, flags <= 3,
      type == 15 || (type == 9 && [0x10, 0x11].contains(data[2]))
    else { throw SpeechError.invalid }
    let offset = header + (type == 15 || flags != 0 ? 4 : 0)
    guard data.count >= offset + 4 else { throw SpeechError.invalid }
    func number(at i: Int) -> Int { data[i..<i + 4].reduce(0) { $0 * 256 + Int($1) } }
    guard number(at: offset) == data.count - offset - 4 else { throw SpeechError.invalid }
    if type == 15 { throw SeedServerError(code: number(at: header)) }
    var body = Data(data.dropFirst(offset + 4))
    if data[2] & 15 == 1 {
      var stream = z_stream()
      guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
      else { throw SpeechError.invalid }
      defer { inflateEnd(&stream) }
      var output = [UInt8](repeating: 0, count: 2_097_152)
      stream.avail_in = UInt32(body.count)
      stream.avail_out = UInt32(output.count)
      let status = body.withUnsafeMutableBytes { input in
        output.withUnsafeMutableBufferPointer { out in
          stream.next_in = input.bindMemory(to: UInt8.self).baseAddress
          stream.next_out = out.baseAddress
          return inflate(&stream, Z_FINISH)
        }
      }
      guard status == Z_STREAM_END, stream.avail_in == 0 else { throw SpeechError.invalid }
      body = Data(output.prefix(Int(stream.total_out)))
    }
    return ((try object(body)["result"] as? JSON)?["text"] as? String, flags & 2 != 0)
  }
  func receive(_ socket: Socket) async throws -> String {
    var result = ""
    while true {
      let message: URLSessionWebSocketTask.Message
      do {
        message = try await socket.receive()
      } catch {
        if !result.isEmpty { return result }
        throw error
      }
      guard case .data(let data) = message else { continue }
      let (text, last) = try Self.decode(data)
      if let text, !text.isEmpty { result = text }
      if last { return result }
    }
  }
}
