import Foundation
import ImageIO
import Testing

@testable import SpeakeyCore

private func contrast(_ a: Int, _ b: Int) -> Double {
  func luminance(_ rgb: Int) -> Double {
    func component(_ shift: Int) -> Double {
      let v = Double((rgb >> shift) & 255) / 255
      return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * component(16) + 0.7152 * component(8) + 0.0722 * component(0)
  }
  let x = luminance(a)
  let y = luminance(b)
  return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}
@Test func sevenDistinctThemes() {
  let all = ThemeID.allCases
  #expect(
    all.map(\.rawValue) == [
      "inkManga", "risograph", "warmInk", "coloredPencil", "gouache", "softVinyl", "minimal",
    ])
  #expect(
    all.map { $0.palette().base } == [
      0x0A0C10, 0xF6F1E6, 0xFAF6EE, 0xF9FAF6, 0xF7F3EB, 0xF5DED3, 0x141416,
    ])
  #expect(
    all.map { $0.palette().accent } == [
      0xF8FAFC, 0x1E3A8A, 0x1C1A17, 0x4EA8DE, 0x3B749F, 0x2B2422, 0xF5F5F7,
    ])
  #expect(ThemeID.minimal.supportsAppearanceToggle && ThemeID.minimal.isMinimal)
  #expect(ThemeID.inkManga.supportsAppearanceToggle && !ThemeID.inkManga.isMinimal)
  #expect(ThemeID.minimal.palette(light: true).base == 0xF5F5F7)
  #expect(ThemeID.minimal.palette(light: true).dotOpacity == 0)
  #expect(ThemeID.minimal.palette(light: false).dotOpacity == 0)
  for id in all {
    for light in [false, true] {
      let t = id.palette(light: light)
      for surface in [t.card, t.base, t.side, t.raised, t.input] {
        #expect(contrast(t.text, surface) >= 4.5)
        #expect(contrast(t.secondary, surface) >= 4.5)
      }
      #expect(contrast(t.accent, t.accentInk) >= 4.5)
      #expect(contrast(t.stamp, t.stampInk) >= 4.5)
    }
  }
}
@Test func themeRoundTripAndLegacyFallback() throws {
  let name = "app.speakey.tests." + UUID().uuidString
  let store = try #require(UserDefaults(suiteName: name))
  defer { store.removePersistentDomain(forName: name) }
  var prefs = Preferences()
  #expect(prefs.themeID == .inkManga && !prefs.lightAppearance)
  prefs.service = .fun
  prefs.threshold = 42
  for id in ThemeID.allCases {
    prefs.themeID = id
    store.set(try JSONEncoder().encode(prefs), forKey: "preferences")
    let restored = try JSONDecoder().decode(
      Preferences.self, from: store.data(forKey: "preferences")!)
    #expect(restored.themeID == id)
    #expect(restored.lightAppearance == !id.supportsAppearanceToggle)
  }
  prefs.themeID = .minimal
  prefs.light = true
  store.set(try JSONEncoder().encode(prefs), forKey: "preferences")
  let minimalLight = try JSONDecoder().decode(
    Preferences.self, from: store.data(forKey: "preferences")!)
  #expect(minimalLight.themeID == .minimal && minimalLight.lightAppearance)
  prefs.light = false
  var json = try #require(
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)) as? [String: Any])
  for value: Any? in [nil, "retired", 23, NSNull()] {
    json["themeID"] = value
    let old = try JSONDecoder().decode(
      Preferences.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(old.themeID == .inkManga)
    #expect(old.service == .fun && old.threshold == 42)
  }
}

@Test func transparentThemeIcons() throws {
  let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/ThemeIcons")
  let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter {
    $0.hasSuffix(".png")
  }
  #expect(Set(names) == Set(ThemeID.allCases.map { $0.rawValue + ".png" }))
  var images = Set<Data>()
  for name in names {
    let url = folder.appending(path: name)
    images.insert(try Data(contentsOf: url))
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 512 && image.height == 512)
    let c = try #require(
      CGContext(
        data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 2048,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.draw(image, in: CGRect(x: 0, y: 0, width: 512, height: 512))
    let p = try #require(c.data).assumingMemoryBound(to: UInt8.self)
    func alpha(_ x: Int, _ y: Int) -> UInt8 { p[(y * 512 + x) * 4 + 3] }
    for x in [0, 511] { for y in [0, 511] { #expect(alpha(x, y) == 0) } }
    let interior = 110..<402
    #expect(interior.allSatisfy { y in interior.allSatisfy { x in alpha(x, y) == 255 } })
    let span = (0..<512).filter { alpha($0, 256) > 127 }
    #expect((415...428).contains(span.count))
  }
  #expect(images.count == ThemeID.allCases.count)
}
