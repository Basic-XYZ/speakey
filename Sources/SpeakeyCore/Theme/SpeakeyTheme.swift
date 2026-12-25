public enum ThemeID: String, CaseIterable, Codable, Sendable {
  case inkManga, risograph, warmInk, coloredPencil, gouache, softVinyl, minimal
  public var name: String {
    switch self {
    case .inkManga: "黑白墨水漫画"
    case .risograph: "现代 Risograph"
    case .warmInk: "暖纸墨线"
    case .coloredPencil: "彩铅涂鸦"
    case .gouache: "聚光水粉"
    case .softVinyl: "软偶潮玩"
    case .minimal: "原生极简"
    }
  }
  public var supportsAppearanceToggle: Bool { self == .inkManga || self == .minimal }
  public var isMinimal: Bool { self == .minimal }
  public func palette(light: Bool = false) -> SpeakeyTheme {
    switch self {
    case .inkManga: light ? .light : .dark
    case .minimal: light ? .minimalLight : .minimalDark
    case .risograph:
      .init(
        accent: 0x1E3A8A, stamp: 0xEB5243, stampInk: 0x101322, highlight: 0xEB5243, peak: 0xEB5243,
        accentInk: 0xFFFFFF, input: 0xF6F1E6, shadow: 0xEB5243, base: 0xF6F1E6, side: 0xFBF8F1,
        card: 0xFBF8F1, raised: 0xF6F1E6, text: 0x182E68, secondary: 0x344C7C, muted: 0x586A91,
        border: 0x1E3A8A, lineOpacity: 1, dotOpacity: 0.12)
    case .warmInk:
      .init(
        accent: 0x1C1A17, stamp: 0xE5B53B, stampInk: 0x1C1A17, highlight: 0xE5B53B, peak: 0xE88D72,
        accentInk: 0xFFFDF8, input: 0xFAF6EE, shadow: 0x1C1A17, base: 0xFAF6EE, side: 0xFFFDF8,
        card: 0xFFFDF8, raised: 0xFAF6EE, text: 0x1C1A17, secondary: 0x534D44, muted: 0x746D60,
        border: 0x1C1A17, lineOpacity: 1, dotOpacity: 0.075)
    case .coloredPencil:
      .init(
        accent: 0x4EA8DE, stamp: 0xF2845C, stampInk: 0x19232F, highlight: 0x4EA8DE, peak: 0x40916C,
        accentInk: 0x12202B, input: 0xF3F7F9, shadow: 0x85BADD, base: 0xF9FAF6, side: 0xFFFFFF,
        card: 0xFFFFFF, raised: 0xF1F7FC, text: 0x2E3440, secondary: 0x465566, muted: 0x59697A,
        border: 0x2E3440, lineOpacity: 0.92, dotOpacity: 0.1)
    case .gouache:
      .init(
        accent: 0x3B749F, stamp: 0xE47D44, stampInk: 0x17242C, highlight: 0xE47D44, peak: 0xE47D44,
        accentInk: 0xFFFFFF, input: 0xF5F0E7, shadow: 0x87AAC4, base: 0xF7F3EB, side: 0xFFFBF4,
        card: 0xFFFBF4, raised: 0xE6EFF3, text: 0x1C405A, secondary: 0x385870, muted: 0x5C7487,
        border: 0x3B749F, lineOpacity: 0.95, dotOpacity: 0.09)
    case .softVinyl:
      .init(
        accent: 0x2B2422, stamp: 0x2B2422, stampInk: 0xFFF6F1, highlight: 0x2B2422, peak: 0xA65743,
        accentInk: 0xFFF6F1, input: 0xFAE7DD, shadow: 0x793F2F, base: 0xF5DED3, side: 0xFFF6F1,
        card: 0xFFF6F1, raised: 0xFAE7DD, text: 0x2B2422, secondary: 0x644D45, muted: 0x805F52,
        border: 0x2B2422, lineOpacity: 0.76, dotOpacity: 0)
    }
  }
}
public struct SpeakeyTheme: Sendable {
  public let accent, stamp, stampInk, highlight, peak: Int
  public let accentInk, input, shadow: Int
  public let base, side, card, raised, text, secondary, muted, border: Int
  public let lineOpacity, dotOpacity: Double
  public static let dark = Self(
    accent: 0xF8FAFC, stamp: 0xF8FAFC, stampInk: 0x0A0C10, highlight: 0xF8FAFC, peak: 0xF8FAFC,
    accentInk: 0x0A0C10, input: 0x0C0F15, shadow: 0x263042, base: 0x0A0C10, side: 0x12151D,
    card: 0x12151D,
    raised: 0x191F2B, text: 0xF8FAFC, secondary: 0xB4C0D1, muted: 0x64748B, border: 0xE2E8F0,
    lineOpacity: 0.72, dotOpacity: 0.06)
  public static let light = Self(
    accent: 0x0F172A, stamp: 0x0F172A, stampInk: 0xFFFFFF, highlight: 0x0F172A, peak: 0x0F172A,
    accentInk: 0xFFFFFF, input: 0xF3F5F9, shadow: 0x0F172A, base: 0xF6F8FB, side: 0xFFFFFF,
    card: 0xFFFFFF,
    raised: 0xF3F5F9, text: 0x0F172A, secondary: 0x475569, muted: 0x64748B, border: 0x0F172A,
    lineOpacity: 1, dotOpacity: 0.065)
  public static let minimalLight = Self(
    accent: 0x1D1D1F, stamp: 0xEAEAEE, stampInk: 0x2C2C30, highlight: 0x1D1D1F, peak: 0x1D1D1F,
    accentInk: 0xFFFFFF, input: 0xF4F4F6, shadow: 0x000000, base: 0xF5F5F7, side: 0xFBFBFD,
    card: 0xFFFFFF,
    raised: 0xEFEFF2, text: 0x1D1D1F, secondary: 0x5E5E63, muted: 0x76767B, border: 0x1D1D1F,
    lineOpacity: 0.11, dotOpacity: 0)
  public static let minimalDark = Self(
    accent: 0xF5F5F7, stamp: 0x2C2C31, stampInk: 0xE5E5EA, highlight: 0xF5F5F7, peak: 0xF5F5F7,
    accentInk: 0x141416, input: 0x1A1A1E, shadow: 0x000000, base: 0x141416, side: 0x1A1A1D,
    card: 0x202024,
    raised: 0x2A2A2F, text: 0xF5F5F7, secondary: 0xA1A1A6, muted: 0x7C7C82, border: 0xFFFFFF,
    lineOpacity: 0.12, dotOpacity: 0)
}

/// Point sizes, independent of the backing screen scale.
public enum ComicHUDMetrics {
  public static let bodyWidth = 168.0, liveBodyWidth = 204.0, bodyHeight = 30.0, tail = 6.0
  public static let waveWidth = 64.0, waveHeight = 16.0
  public static let liveWaveWidth = 20.0, liveWaveHeight = 14.0
  public static let panelWidth = 220.0, panelHeight = 80.0
  public static let outline = 1.9, offset = 2.75
}
