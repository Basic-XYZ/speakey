import Foundation
import ImageIO
import Testing

@Test func appIconAndTemplate() throws {
  let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources")
  let icons = try #require(
    CGImageSourceCreateWithURL(resources.appending(path: "AppIcon.icns") as CFURL, nil))
  let sizes = try (0..<CGImageSourceGetCount(icons)).map { index in
    let image = try #require(CGImageSourceCreateImageAtIndex(icons, index, nil))
    #expect(image.width == image.height)
    #expect(image.alphaInfo != .none)
    return image.width
  }
  #expect(Set(sizes) == [16, 32, 64, 128, 256, 512, 1024])
  let source = try #require(
    CGImageSourceCreateWithURL(resources.appending(path: "MenuTemplate.png") as CFURL, nil))
  let template = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(template.width == 36 && template.height == 36)
  #expect(template.alphaInfo != .none)
}
