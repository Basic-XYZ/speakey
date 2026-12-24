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
    let n = image.width
    let c = try #require(
      CGContext(
        data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
    let pixels = try #require(c.data).assumingMemoryBound(to: UInt8.self)
    for corner in [0, n - 1, n * (n - 1), n * n - 1] {
      #expect(pixels[corner * 4 + 3] == 0)
    }
    if n >= 128 {
      var white = 0
      var black = 0
      for i in 0..<n * n where pixels[4 * i + 3] == 255 {
        if pixels[4 * i] > 244 { white += 1 }
        if pixels[4 * i] < 12 { black += 1 }
      }
      #expect(white > n * n / 10)
      #expect(black > n * n / 4)
      let span = (0..<n).filter { pixels[4 * (n * n / 2 + $0) + 3] > 127 }
      #expect((0.807...0.84).contains(Double(span.count) / Double(n)))
      let interior = (n / 4)..<(3 * n / 4)
      #expect(
        interior.allSatisfy { y in interior.allSatisfy { x in pixels[4 * (y * n + x) + 3] == 255 } }
      )
    }
    return image.width
  }
  #expect(Set(sizes) == [16, 32, 64, 128, 256, 512, 1024])
  let source = try #require(
    CGImageSourceCreateWithURL(resources.appending(path: "MenuTemplate.png") as CFURL, nil))
  let template = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(template.width == 36 && template.height == 36)
  #expect(template.alphaInfo != .none)
}
