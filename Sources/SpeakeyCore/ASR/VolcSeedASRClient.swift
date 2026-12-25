import Foundation
import zlib

struct SeedServerError: LocalizedError, Equatable {
  let code: Int
  var errorDescription: String? { "火山语音识别请求失败（错误码 \(code)）" }
}

private final class SeedPrewarmGate: @unchecked Sendable {
  private let lock = NSLock()
  private var lastPrewarmAt: Date = .distantPast
  func shouldPrewarm(minInterval: TimeInterval = 25) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let now = Date()
    guard now.timeIntervalSince(lastPrewarmAt) >= minInterval else { return false }
    lastPrewarmAt = now
    return true
  }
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
  let dialogContext: [String]
  let enableNonstream: Bool
  let onPartial: (@Sendable (String, Bool) -> Void)?
  private static let prewarmGate = SeedPrewarmGate()

  static let socketSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.timeoutIntervalForRequest = 6
    config.timeoutIntervalForResource = 300
    return URLSession(configuration: config)
  }()

  public init(
    apiKey: String, hotwords: [String], dialogContext: [String] = [],
    enableNonstream: Bool = true, onPartial: (@Sendable (String, Bool) -> Void)? = nil
  ) {
    auth = .key(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
    self.hotwords = hotwords
    self.dialogContext = dialogContext
    self.enableNonstream = enableNonstream
    self.onPartial = onPartial
  }
  public init(
    appID: String, token: String, hotwords: [String], dialogContext: [String] = [],
    enableNonstream: Bool = true, onPartial: (@Sendable (String, Bool) -> Void)? = nil
  ) {
    auth = .legacy(
      appID.trimmingCharacters(in: .whitespacesAndNewlines),
      token.trimmingCharacters(in: .whitespacesAndNewlines))
    self.hotwords = hotwords
    self.dialogContext = dialogContext
    self.enableNonstream = enableNonstream
    self.onPartial = onPartial
  }
  public init(
    read: (String) throws -> String?, hotwords: [String], dialogContext: [String] = [],
    enableNonstream: Bool = true, onPartial: (@Sendable (String, Bool) -> Void)? = nil
  ) throws {
    func value(_ slot: String) throws -> String? {
      guard let text = try read(slot)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !text.isEmpty
      else { return nil }
      return text
    }
    if let key = try value(Slot.apiKey) {
      self.init(
        apiKey: key, hotwords: hotwords, dialogContext: dialogContext,
        enableNonstream: enableNonstream, onPartial: onPartial)
    } else {
      guard let app = try value(Slot.appID), let token = try value(Slot.token) else {
        throw SpeechError.credentials
      }
      self.init(
        appID: app, token: token, hotwords: hotwords, dialogContext: dialogContext,
        enableNonstream: enableNonstream, onPartial: onPartial)
    }
  }

  /// Pre-warms DNS + TCP + TLS 1.3 Session Ticket directly to `openspeech.bytedance.com` (rate-limited <= 1x/25s).
  public static func prewarmStandby() {
    guard prewarmGate.shouldPrewarm(), let url = URL(string: "https://openspeech.bytedance.com/")
    else { return }
    var req = URLRequest(url: url, timeoutInterval: 3)
    req.httpMethod = "HEAD"
    socketSession.dataTask(with: req) { _, _, _ in }.resume()
  }

  func request() throws -> URLRequest {
    var r = URLRequest(
      url: URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")!)
    r.timeoutInterval = 5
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
      "enable_ddc": false,
      "enable_nonstream": enableNonstream,
      "show_utterances": true,
      "result_type": "full",
    ]
    let trimmedWords = hotwords.prefix(65).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let trimmedDialog = dialogContext
      .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).suffix(120)) }
      .filter { !$0.isEmpty }
      .prefix(2)
    var ctx: JSON = [:]
    if !trimmedWords.isEmpty {
      ctx["hotwords"] = trimmedWords.map { ["word": $0] }
    }
    if !trimmedDialog.isEmpty {
      ctx["context_type"] = "dialog_ctx"
      ctx["context_data"] = trimmedDialog.map { ["text": $0] }
    }
    if !ctx.isEmpty {
      req["corpus"] = ["context": try json(ctx)]
    }
    let body: JSON = [
      "user": ["uid": "Speakey"],
      "audio": ["format": "pcm", "codec": "raw", "rate": 16000, "bits": 16, "channel": 1],
      "request": req,
    ]
    return try JSONSerialization.data(withJSONObject: body)
  }

  /// Uncompressed wire frame helper (kept exact for unit contract tests).
  func frame(_ type: UInt8, _ data: Data) -> Data {
    var size = UInt32(data.count).bigEndian
    return Data([0x11, type, type == 0x10 ? 0x10 : 0, 0]) + withUnsafeBytes(of: &size) { Data($0) }
      + data
  }

  /// Gzip-compressed binary wire frame (cuts uplink PCM bandwidth 45-65% on weak networks).
  func gzipFrame(_ type: UInt8, _ data: Data) -> Data {
    let compressed = Self.gzipCompress(data)
    let serial: UInt8 = type == 0x10 ? 0x10 : 0x00
    var size = UInt32(compressed.count).bigEndian
    return Data([0x11, type, serial | 0x01, 0]) + withUnsafeBytes(of: &size) { Data($0) }
      + compressed
  }

  static func gzipCompress(_ data: Data) -> Data {
    guard !data.isEmpty else {
      // Valid empty gzip member so final empty packets decode cleanly.
      var stream = z_stream()
      guard
        deflateInit2_(
          &stream, Z_BEST_SPEED, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
          ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
      else { return Data() }
      defer { deflateEnd(&stream) }
      var out = [UInt8](repeating: 0, count: 64)
      stream.avail_in = 0
      stream.avail_out = UInt32(out.count)
      let status = out.withUnsafeMutableBufferPointer { buf -> Int32 in
        stream.next_out = buf.baseAddress
        return deflate(&stream, Z_FINISH)
      }
      guard status == Z_STREAM_END else { return Data() }
      return Data(out.prefix(Int(stream.total_out)))
    }
    var stream = z_stream()
    guard
      deflateInit2_(
        &stream, Z_BEST_SPEED, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
        ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
    else { return data }
    defer { deflateEnd(&stream) }
    var out = [UInt8](repeating: 0, count: max(128, data.count + (data.count >> 3) + 64))
    stream.avail_in = UInt32(data.count)
    stream.avail_out = UInt32(out.count)
    let status = data.withUnsafeBytes { input -> Int32 in
      out.withUnsafeMutableBufferPointer { output -> Int32 in
        stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
        stream.next_out = output.baseAddress
        return deflate(&stream, Z_FINISH)
      }
    }
    guard status == Z_STREAM_END else { return data }
    return Data(out.prefix(Int(stream.total_out)))
  }

  func begin(_ socket: Socket) async throws {
    try await socket.send(.data(gzipFrame(0x10, try payload())))
  }
  func send(_ socket: Socket, _ data: Data) async throws {
    try await socket.send(.data(gzipFrame(0x20, data)))
  }
  func finish(_ socket: Socket) async throws {
    try await socket.send(.data(gzipFrame(0x22, Data())))
  }

  static func decodePacket(_ data: Data) throws -> (text: String?, isFinal: Bool, isDefinite: Bool)
  {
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
      let chunkSize = max(4096, min(65_536, body.count * 4))
      var chunk = [UInt8](repeating: 0, count: chunkSize)
      var inflated = Data()
      inflated.reserveCapacity(chunkSize)
      let status: Int32 = body.withUnsafeBytes { input in
        stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
        stream.avail_in = UInt32(body.count)
        while true {
          stream.avail_out = UInt32(chunkSize)
          let step: Int32 = chunk.withUnsafeMutableBufferPointer { out in
            stream.next_out = out.baseAddress
            return inflate(&stream, Z_NO_FLUSH)
          }
          let produced = chunkSize - Int(stream.avail_out)
          if produced > 0 {
            inflated.append(chunk, count: produced)
            if inflated.count > 2_097_152 { return Z_BUF_ERROR }
          }
          if step == Z_STREAM_END { return Z_STREAM_END }
          if step != Z_OK { return step }
        }
      }
      guard status == Z_STREAM_END, stream.avail_in == 0 else { throw SpeechError.invalid }
      body = inflated
    }
    let resultObj = try object(body)["result"] as? JSON
    let text = resultObj?["text"] as? String
    let utterances = resultObj?["utterances"] as? [JSON]
    let isDefinite = (utterances?.last?["definite"] as? Bool) ?? false
    return (text, flags & 2 != 0, isDefinite)
  }

  static func decode(_ data: Data) throws -> (String?, Bool) {
    let packet = try decodePacket(data)
    return (packet.text, packet.isFinal)
  }

  func receive(_ socket: Socket) async throws -> String {
    var result = ""
    while true {
      let message = try await socket.receive()
      guard case .data(let data) = message else { continue }
      let packet = try Self.decodePacket(data)
      if let text = packet.text, !text.isEmpty {
        result = text
        onPartial?(text, packet.isDefinite || packet.isFinal)
      }
      if packet.isFinal { return result }
    }
  }
}
