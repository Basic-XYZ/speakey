import Foundation

/// A late probe must never overwrite a newer result or describe a changed configuration.
public struct ProbeTickets<Key: Hashable & Sendable>: Sendable {
  private var current = [Key: UUID]()
  public init() {}
  public mutating func begin(_ key: Key) -> UUID {
    let id = UUID()
    current[key] = id
    return id
  }
  public func isCurrent(_ id: UUID, for key: Key) -> Bool { current[key] == id }
  public mutating func invalidate() { current.removeAll() }
}

public enum SpeechService: String, Codable, CaseIterable, Sendable {
  case seed = "Seed-ASR 2.0"
  case fun = "Fun-ASR"
  case qwen = "Qwen-ASR"
}
public enum TriggerMode: String, Codable, CaseIterable, Sendable {
  case toggle = "点按开关"
  case hold = "按住说话"
}
public enum ProviderStatus: String, Sendable {
  case active = "使用中"
  case configured = "已配置"
  case missing = "未配置"
  case backup = "备选"
}

public struct Preferences: Codable, Sendable {
  public init() {}
  public var themeID: ThemeID = .inkManga
  public var lightAppearance: Bool { !themeID.supportsAppearanceToggle || light }
  public var customPolishPrompt: String?
  public var polishEnabled: Bool?
  public var pauseMusic: Bool?
  public var keepRecordings: Bool?
  public var inputContext: Bool?
  public var screenContext: Bool?
  public var offlineID: OfflineModelID?
  public var triggerMode: TriggerMode?
  public var effectiveTriggerMode: TriggerMode { triggerMode ?? .toggle }
  public var autoUpdateEnabled: Bool?
  public var effectiveAutoUpdate: Bool { autoUpdateEnabled ?? true }
  public var skippedVersion: String?
  public var updateRepo: String?
  public var mirrors: [String: String]?
  public var adapters: [String: String]?
  public var polishPrompt: String { PolishStyle.effective(customPolishPrompt) }
  public var polishing: Bool { !main.isEmpty && polishEnabled != false }
  public func status(_ id: String, configured: Bool) -> ProviderStatus {
    guard configured else { return .missing }
    if polishing && id == main { return .active }
    return id == backup ? .backup : .configured
  }
  public mutating func selectMain(_ id: String) {
    main = id
    if backup == id { backup = "" }
    polishEnabled = !id.isEmpty
  }
  public mutating func saved(_ config: LLMProviderConfig, configured: Bool) {
    guard let index = models.firstIndex(where: { $0.id == config.id }) else { return }
    models[index] = config
    if main.isEmpty && configured { selectMain(config.id) }
  }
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
  public init(from decoder: Decoder) throws {
    let data = try decoder.container(keyedBy: CodingKeys.self)
    themeID = try data.decode(ThemeID.self, forKey: .themeID)
    if let value = try data.decodeIfPresent(String.self, forKey: .excluded) { excluded = value }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .clipboard) { clipboard = value }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .sounds) { sounds = value }
    if let value = try data.decodeIfPresent(String.self, forKey: .mirror) { mirror = value }
    if let value = try data.decodeIfPresent(String.self, forKey: .adapterPath) {
      adapterPath = value
    }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .light) { light = value }
    if let value = try data.decodeIfPresent(SpeechService.self, forKey: .service) {
      service = value
    }
    if let value = try data.decodeIfPresent(String.self, forKey: .workspace) { workspace = value }
    if let value = try data.decodeIfPresent(String.self, forKey: .vocabulary) { vocabulary = value }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .automatic) { automatic = value }
    if let value = try data.decodeIfPresent(String.self, forKey: .main) { main = value }
    if let value = try data.decodeIfPresent(String.self, forKey: .backup) { backup = value }
    if let value = try data.decodeIfPresent([LLMProviderConfig].self, forKey: .models) {
      models = value
    }
    if let value = try data.decodeIfPresent(Int.self, forKey: .threshold) { threshold = value }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .duck) { duck = value }
    if let value = try data.decodeIfPresent(UInt16.self, forKey: .key) { key = value }
    if let value = try data.decodeIfPresent(UInt.self, forKey: .flags) { flags = value }
    if let value = try data.decodeIfPresent(String.self, forKey: .keyName) { keyName = value }
    if let value = try data.decodeIfPresent(String.self, forKey: .customPolishPrompt) {
      customPolishPrompt = value
    }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .polishEnabled) {
      polishEnabled = value
    }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .pauseMusic) { pauseMusic = value }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .keepRecordings) {
      keepRecordings = value
    }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .inputContext) {
      inputContext = value
    }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .screenContext) {
      screenContext = value
    }
    if let value = try data.decodeIfPresent(OfflineModelID.self, forKey: .offlineID) {
      offlineID = value
    }
    if let value = try data.decodeIfPresent(TriggerMode.self, forKey: .triggerMode) {
      triggerMode = value
    }
    if let value = try data.decodeIfPresent(Bool.self, forKey: .autoUpdateEnabled) {
      autoUpdateEnabled = value
    }
    if let value = try data.decodeIfPresent(String.self, forKey: .skippedVersion) {
      skippedVersion = value
    }
    if let value = try data.decodeIfPresent(String.self, forKey: .updateRepo) {
      updateRepo = value
    }
    if let value = try data.decodeIfPresent([String: String].self, forKey: .mirrors) {
      mirrors = value
    }
    if let value = try data.decodeIfPresent([String: String].self, forKey: .adapters) {
      adapters = value
    }
    let saved = models
    models = LLMProviderConfig.presets.map { preset in
      saved.first { $0.id == preset.id } ?? preset
    }
    if !models.contains(where: { $0.id == main }) { main = "" }
    if main == backup || !models.contains(where: { $0.id == backup }) { backup = "" }
  }
}

// Handle legacy records and unknown theme IDs without resetting unrelated preferences.
extension KeyedDecodingContainer {
  fileprivate func decode(_ type: ThemeID.Type, forKey key: Key) throws -> ThemeID {
    guard let raw = try? decode(String.self, forKey: key) else { return .inkManga }
    return ThemeID(rawValue: raw) ?? .inkManga
  }
}
