#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Source artwork is intentionally kept out of the application bundle.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let build = root.appending(path: "build")
let resources = root.appending(path: "Resources")
let set = build.appending(path: "AppIcon.iconset")
let fm = FileManager.default
for url in [resources, set] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    colorSpace: space,
    components: [
      CGFloat(hex >> 16) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, alpha,
    ])!
}
func canvas(_ size: Int) -> CGContext {
  CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
let input = resources.appending(path: "icon-sk-source.png")
guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
  let image = CGImageSourceCreateImageAtIndex(src, 0, nil), image.width == image.height
else { throw CocoaError(.fileReadCorruptFile) }
let side = image.width
let master = canvas(side)
master.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
let rgba = master.data!.assumingMemoryBound(to: UInt8.self)
// Flood only the light area reachable from the canvas edge. Dark ink separates
// the white SK lettering and interior halftones from the exterior matte.
var visited = [Bool](repeating: false, count: side * side)
var queue = [0]
visited[0] = true
while let index = queue.popLast() {
  let x = index % side
  let y = index / side
  let offset = index * 4
  let luma = Int(rgba[offset])
  if luma <= 8 { continue }
  // Undo white compositing on the antialiased black contour.
  rgba[offset] = 0
  rgba[offset + 1] = 0
  rgba[offset + 2] = 0
  rgba[offset + 3] = luma > 235 ? 0 : UInt8(255 - luma)
  for next in [
    x > 0 ? index - 1 : index, x + 1 < side ? index + 1 : index, y > 0 ? index - side : index,
    y + 1 < side ? index + side : index,
  ] where !visited[next] {
    visited[next] = true
    queue.append(next)
  }
}
var left = side
var right = 0
var top = side
var bottom = 0
for i in 0..<side * side where rgba[i * 4 + 3] > 127 {
  left = min(left, i % side)
  right = max(right, i % side)
  top = min(top, i / side)
  bottom = max(bottom, i / side)
}
let bounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
guard bounds.width > CGFloat(side) * 0.8, bounds.width < CGFloat(side) * 0.95,
  let artwork = master.makeImage()?.cropping(to: bounds.insetBy(dx: -2, dy: -2))
else { throw CocoaError(.fileReadCorruptFile) }
func draw(_ size: Int) -> CGImage {
  let c = canvas(size)
  c.interpolationQuality = .high
  let width = CGFloat(size) * 0.824
  let margin = (CGFloat(size) - width) / 2
  if size >= 64 {
    c.setShadow(
      offset: CGSize(width: 0, height: -CGFloat(size) * 0.012), blur: CGFloat(size) * 0.016,
      color: color(0x000000, 0.23))
  }
  c.draw(artwork, in: CGRect(x: margin, y: margin, width: width, height: width))
  return c.makeImage()!
}
func proof(_ image: CGImage) -> CGImage {
  let c = canvas(512)
  for y in 0..<32 {
    for x in 0..<32 {
      let light = x < 16
      let alt = (x + y) % 2 == 0
      c.setFillColor(color(light ? (alt ? 0xFFFFFF : 0xE2E8F0) : (alt ? 0x263042 : 0x161C25)))
      c.fill(CGRect(x: x * 16, y: y * 16, width: 16, height: 16))
    }
  }
  c.draw(image, in: CGRect(x: 0, y: 0, width: 512, height: 512))
  return c.makeImage()!
}
func png(_ image: CGImage, _ url: URL) throws {
  guard
    let out = CGImageDestinationCreateWithURL(
      url as CFURL, UTType.png.identifier as CFString, 1, nil)
  else { throw CocoaError(.fileWriteUnknown) }
  CGImageDestinationAddImage(out, image, nil)
  guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
}
for pointSize in [16, 32, 128, 256, 512] {
  for factor in [1, 2] {
    let image = draw(pointSize * factor)
    let name = "icon_\(pointSize)x\(pointSize)" + (factor == 2 ? "@2x" : "") + ".png"
    try png(image, set.appending(path: name))
    if pointSize == 512 && factor == 1 {
      try png(proof(image), build.appending(path: "appicon-preview.png"))
    }
  }
}
let utility = Process()
utility.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
utility.arguments = ["-c", "icns", set.path, "-o", resources.appending(path: "AppIcon.icns").path]
try utility.run()
utility.waitUntilExit()
guard utility.terminationStatus == 0 else { exit(utility.terminationStatus) }

// Isolate the bright strokes as an alpha mask. Threshold the small dots after
// downsampling to keep the monogram legible at the menu bar's 18 pt size.
let menu = canvas(36)
menu.interpolationQuality = .high
menu.draw(artwork, in: CGRect(x: 0, y: 0, width: 36, height: 36))
let pixels = menu.data!.assumingMemoryBound(to: UInt8.self)
for i in stride(from: 0, to: 36 * 36 * 4, by: 4) {
  let ink = min(255, max(0, (Int(pixels[i]) - 62) * 2))
  pixels[i] = 0
  pixels[i + 1] = 0
  pixels[i + 2] = 0
  pixels[i + 3] = UInt8(ink)
}
try png(menu.makeImage()!, resources.appending(path: "MenuTemplate.png"))
