import SpeakeyCore
import SwiftUI

@MainActor enum ThemeImages {
  private static var cache = [ThemeID: NSImage]()
  static func icon(_ id: ThemeID) -> NSImage {
    if let image = cache[id] { return image }
    let image = load("ThemeIcons/" + id.rawValue + ".png")
    cache[id] = image
    return image
  }
  static let menu: NSImage = {
    let image = load("MenuTemplate.png")
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = true
    return image
  }()
  private static func load(_ name: String) -> NSImage {
    let bundled = Bundle.main.resourceURL?.appending(path: name)
    #if DEBUG
      let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources")
        .appending(path: name)
      let file: URL? =
        bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? source
    #else
      let file = bundled
    #endif
    guard let file, let image = NSImage(contentsOf: file) else {
      assertionFailure("Missing bundled brand asset " + name)
      return NSApp.applicationIconImage
    }
    return image
  }
}
struct SpeakeyBrandMark: View {
  let id: ThemeID
  var size: CGFloat = 48
  var body: some View {
    Image(nsImage: ThemeImages.icon(id)).resizable().interpolation(.high).frame(
      width: size, height: size
    ).accessibilityHidden(true)
  }
}
