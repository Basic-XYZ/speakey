import Foundation

public struct AliyunFunASRClient: StreamingProvider {
  static let socketSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.timeoutIntervalForRequest = 6
    config.timeoutIntervalForResource = 300
    return URLSession(configuration: config)
  }()

  let key: String, workspace: String, vocabulary: String, qwen: Bool
  let hotwords: [String]
  let onPartial: (@Sendable (String, Bool) -> Void)?
  let id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
  public init(
    key: String, workspace: String = "", vocabulary: String = "",
    hotwords: [String] = [], qwen: Bool = false,
    onPartial: (@Sendable (String, Bool) -> Void)? = nil
  ) {
    self.hotwords = hotwords
    self.key = key
    self.workspace = workspace
    self.vocabulary = vocabulary
    self.qwen = qwen
    self.onPartial = onPartial
  }
  func request() throws -> URLRequest {
    guard !key.isEmpty else { throw SpeechError.credentials }
    guard workspace.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
      throw URLError(.badURL)
    }
    let host =
      workspace.isEmpty ? "dashscope.aliyuncs.com" : workspace + ".cn-beijing.maas.aliyuncs.com"
    let path = qwen ? "/api-ws/v1/realtime?model=qwen3-asr-flash-realtime" : "/api-ws/v1/inference"
    var r = URLRequest(url: URL(string: "wss://" + host + path)!)
    r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    if qwen { r.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta") }
    return r
  }
  func command(_ action: String, _ payload: JSON = [:]) throws -> String {
    if qwen {
      return try json(
        payload.merging(["type": action, "event_id": "event_" + UUID().uuidString]) { a, _ in a })
    }
    return try json([
      "header": ["task_id": id, "action": action, "streaming": "duplex"], "payload": payload,
    ])
  }
  func startMessage() throws -> String {
    if qwen {
      return try command(
        "session.update",
        [
          "session": [
            "input_audio_format": "pcm", "sample_rate": 16000,
            "input_audio_transcription": ["language": "zh"], "turn_detection": NSNull(),
          ]
        ])
    }
    var input = JSON()
    if !hotwords.isEmpty {
      let glossary = String(hotwords.prefix(50).joined(separator: "，").prefix(400))
      input["context"] =
        [["role": "user", "content": [["type": "input_text", "text": glossary]]]] as [JSON]
    }
    var params: JSON = ["format": "pcm", "sample_rate": 16000]
    if !vocabulary.isEmpty { params["vocabulary_id"] = vocabulary }
    return try command(
      "run-task",
      [
        "task_group": "audio", "task": "asr", "function": "recognition",
        "model": "fun-asr-realtime", "parameters": params, "input": input,
      ])
  }
  private func next(_ socket: Socket) async throws -> (String, JSON) {
    guard case .string(let raw) = try await socket.receive() else { throw SpeechError.invalid }
    let value = try object(Data(raw.utf8))
    guard let name = (qwen ? value["type"] : (value["header"] as? JSON)?["event"]) as? String,
      name != "error", name != "task-failed", !name.hasSuffix(".failed")
    else { throw SpeechError.invalid }
    return (name, value)
  }
  func begin(_ socket: Socket) async throws {
    try await socket.send(.string(try startMessage()))
    var event = try await next(socket).0
    if event == "session.created" { event = try await next(socket).0 }
    guard event == (qwen ? "session.updated" : "task-started") else { throw SpeechError.invalid }
  }
  func send(_ socket: Socket, _ data: Data) async throws {
    if qwen {
      try await socket.send(
        .string(try command("input_audio_buffer.append", ["audio": data.base64EncodedString()])))
    } else {
      try await socket.send(.data(data))
    }
  }
  func finish(_ socket: Socket) async throws {
    if qwen { try await socket.send(.string(try command("input_audio_buffer.commit"))) }
    try await socket.send(
      .string(try command(qwen ? "session.finish" : "finish-task", qwen ? [:] : ["input": JSON()])))
  }
  func receive(_ socket: Socket) async throws -> String {
    var result = ""
    var partial = ""
    while true {
      let (event, value) = try await next(socket)
      switch event {
      case "session.finished", "task-finished": return result + partial
      case "conversation.item.input_audio_transcription.completed":
        let piece = value["transcript"] as? String ?? ""
        result += piece
        if !result.isEmpty { onPartial?(result, true) }
      case "result-generated":
        if let output = (value["payload"] as? JSON)?["output"] as? JSON,
          let sentence = output["sentence"] as? JSON, let text = sentence["text"] as? String
        {
          partial = text
          let ended = sentence["sentence_end"] as? Bool == true || sentence["end_time"] is NSNumber
          if ended {
            result += text
            partial = ""
          }
          let combined = result + partial
          if !combined.isEmpty { onPartial?(combined, ended) }
        }
      default: continue
      }
    }
  }
}
