import Foundation

public struct ASRRouter: ASRProvider {
  let primary: any ASRProvider
  let automatic: Bool
  public init(_ primary: any ASRProvider, automatic: Bool) {
    self.primary = primary
    self.automatic = automatic
  }
  public func transcribe(_ audio: AudioStream) async throws -> String {
    do { return try await primary.transcribe(audio) } catch let error as URLError
      where automatic
      && [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost].contains(error.code)
    {
      return try await OfflineASRPlaceholder().transcribe(audio)
    }
  }
}
