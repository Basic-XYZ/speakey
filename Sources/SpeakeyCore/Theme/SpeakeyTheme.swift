public enum Accent: String, CaseIterable, Sendable {
  case silver = "曜石冷银"
  case blue = "极光钴蓝"
  case green = "翡翠青绿"
  case violet = "暮光靛紫"
  case amber = "信号琥珀"
  public func rgb(light: Bool) -> Int {
    switch self {
    case .silver: light ? 0x0F172A : 0xE2E8F0
    case .blue: 0x3B82F6
    case .green: 0x10B981
    case .violet: 0x818CF8
    case .amber: 0xF59E0B
    }
  }
}
public struct SpeakeyTheme: Sendable {
  public let base, side, card, raised, text, secondary, muted, border: Int
  public static let dark = Self(
    base: 0x090B0F, side: 0x0E1117, card: 0x131720, raised: 0x191F2B, text: 0xF1F5F9,
    secondary: 0x94A3B8, muted: 0x64748B, border: 0xE2E8F0)
  public static let light = Self(
    base: 0xF4F6FA, side: 0xECEFF5, card: 0xFFFFFF, raised: 0xECEFF5, text: 0x0F172A,
    secondary: 0x475569, muted: 0x64748B, border: 0x0F172A)
}
