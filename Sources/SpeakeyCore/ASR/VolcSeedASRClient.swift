import Foundation
import zlib

public struct VolcSeedASRClient: StreamingProvider {
  let appID: String, token: String, hotwords: [String]
  public init(appID: String, token: String, hotwords: [String]) {
    self.appID = appID
    self.token = token
    self.hotwords = hotwords
  }
  func request() throws -> URLRequest {
    guard !appID.isEmpty, !token.isEmpty else { throw SpeechError.credentials }
    var r = URLRequest(
      url: URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")!)
    r.allHTTPHeaderFields = [
      "X-Api-App-Key": appID, "X-Api-Access-Key": token,
      "X-Api-Resource-Id": "volc.seedasr.sauc.duration", "X-Api-Connect-Id": UUID().uuidString,
    ]
    return r
  }
  func payload() throws -> Data {
    let context = try json(["hotwords": hotwords.prefix(100).map { ["word": $0] }])
    let body: JSON = [
      "user": ["uid": "Speakey"],
      "audio": ["format": "pcm", "rate": 16000, "bits": 16, "channel": 1],
      "request": [
        "model_name": "bigmodel", "enable_itn": true, "enable_punc": true,
        "corpus": ["context": context],
      ],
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
    guard data.count >= 8, data[1] >> 4 == 9 else { throw SpeechError.invalid }
    let flags = data[1] & 15
    let offset = Int(data[0] & 15) * 4 + (flags & 1 == 1 ? 4 : 0)
    guard offset >= 4, data.count >= offset + 4 else { throw SpeechError.invalid }
    let size = data[offset..<offset + 4].reduce(0) { $0 * 256 + Int($1) }
    var body = Data(data.dropFirst(offset + 4))
    guard size == body.count else { throw SpeechError.invalid }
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
      guard status == Z_STREAM_END else { throw SpeechError.invalid }
      body = Data(output.prefix(Int(stream.total_out)))
    }
    return ((try object(body)["result"] as? JSON)?["text"] as? String, flags & 2 != 0)
  }
  func receive(_ socket: Socket) async throws -> String {
    var result = ""
    while case .data(let data) = try await socket.receive() {
      let (text, last) = try Self.decode(data)
      if let text, !text.isEmpty { result = text }
      if last { return result }
    }
    throw SpeechError.invalid
  }
}
