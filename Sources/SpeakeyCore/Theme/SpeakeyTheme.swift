public struct SpeakeyTheme: Sendable {
  public var accent: Int { text }
  public let accentInk, input, shadow: Int
  public let base, side, card, raised, text, secondary, muted, border: Int
  public let lineOpacity, dotOpacity: Double
  public static let dark = Self(
    accentInk: 0x0A0C10, input: 0x0C0F15, shadow: 0x263042, base: 0x0A0C10, side: 0x12151D,
    card: 0x12151D,
    raised: 0x191F2B, text: 0xF8FAFC, secondary: 0xB4C0D1, muted: 0x64748B, border: 0xE2E8F0,
    lineOpacity: 0.72, dotOpacity: 0.06)
  public static let light = Self(
    accentInk: 0xFFFFFF, input: 0xF3F5F9, shadow: 0x0F172A, base: 0xF6F8FB, side: 0xFFFFFF,
    card: 0xFFFFFF,
    raised: 0xF3F5F9, text: 0x0F172A, secondary: 0x475569, muted: 0x64748B, border: 0x0F172A,
    lineOpacity: 1, dotOpacity: 0.065)
}

/// Point sizes, independent of the backing screen scale.
public enum ComicHUDMetrics {
  public static let bodyWidth = 168.0, bodyHeight = 30.0, tail = 6.0
  public static let waveWidth = 64.0, waveHeight = 16.0
  public static let panelWidth = 220.0, panelHeight = 80.0
  public static let outline = 1.9, offset = 2.75
}
