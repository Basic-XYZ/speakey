public enum ModelState: Sendable, Equatable {
  case absent, requested
  case downloading(Double)
  case ready
  case failed(String)
}
public protocol ModelManager: Sendable {
  var state: ModelState { get async }
  func download() async throws
  func cancel() async
}
public struct OfflineASRPlaceholder: ASRProvider {
  public init() {}
  public func transcribe(_ audio: AudioStream) async throws -> String { throw SpeechError.offline }
}
