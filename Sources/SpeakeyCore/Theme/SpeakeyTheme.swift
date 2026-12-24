public struct SpeakeyTheme: Sendable {
  public var accent: Int { text }
  public let accentInk, input: Int
  public let base, side, card, raised, text, secondary, muted, border: Int
  public static let dark = Self(
    accentInk: 0x090B0F, input: 0x0C0F15, base: 0x090B0F, side: 0x0E1117, card: 0x131720,
    raised: 0x191F2B, text: 0xF1F5F9,
    secondary: 0x94A3B8, muted: 0x64748B, border: 0xE2E8F0)
  public static let light = Self(
    accentInk: 0xFFFFFF, input: 0xF3F5F9, base: 0xF4F6FA, side: 0xECEFF5, card: 0xFFFFFF,
    raised: 0xECEFF5, text: 0x0F172A,
    secondary: 0x475569, muted: 0x64748B, border: 0x0F172A)
}
