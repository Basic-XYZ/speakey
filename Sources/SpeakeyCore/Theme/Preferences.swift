public enum SpeechService: String, Codable, CaseIterable, Sendable {
  case seed = "Seed-ASR 2.0"
  case fun = "Fun-ASR"
  case qwen = "Qwen-ASR"
}
public struct Preferences: Codable, Sendable {
  public init() {}
  public var themeID: ThemeID = .inkManga
  public var lightAppearance: Bool { themeID != .inkManga || light }
  public var excluded: String?
  public var clipboard: Bool?
  public var sounds: Bool?
  public var mirror: String?
  public var adapterPath: String?
  public var light = false, service = SpeechService.seed, workspace = "",
    vocabulary = "", automatic = true
  public var main = "", backup = "", models = LLMProviderConfig.presets, threshold = 25,
    duck = false
  public var key: UInt16 = 61, flags: UInt = 0, keyName = "右 ⌥"
}

// Handle legacy records and unknown theme IDs without resetting unrelated preferences.
extension KeyedDecodingContainer {
  fileprivate func decode(_ type: ThemeID.Type, forKey key: Key) throws -> ThemeID {
    guard let raw = try? decode(String.self, forKey: key) else { return .inkManga }
    return ThemeID(rawValue: raw) ?? .inkManga
  }
}
