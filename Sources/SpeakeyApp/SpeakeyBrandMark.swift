import SwiftUI

struct SpeakeyBrandMark: View {
  var menu = false
  private static let icon = asset("AppIcon.icns", size: 48)
  private static let template = asset("MenuTemplate.png", size: 18)
  private static func asset(_ name: String, size: CGFloat) -> NSImage {
    let url: URL
    #if DEBUG
      let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources")
      url = Bundle.main.url(forResource: name, withExtension: nil) ?? source.appending(path: name)
    #else
      url = Bundle.main.bundleURL.appending(path: "Contents/Resources/" + name)
    #endif
    guard let image = NSImage(contentsOf: url) else { return NSApp.applicationIconImage }
    image.size = NSSize(width: size, height: size)
    image.isTemplate = name.hasSuffix("Template.png")
    return image
  }
  var body: some View {
    if menu {
      Image(nsImage: Self.template).renderingMode(.template).accessibilityLabel("快语 Speakey")
    } else {
      Image(nsImage: Self.icon).resizable().interpolation(.high).frame(width: 48, height: 48)
        .accessibilityHidden(true)
    }
  }
}
