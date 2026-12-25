#!/usr/bin/env swift
import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Source artwork is intentionally kept out of the application bundle.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let build = root.appending(path: "build")
let resources = root.appending(path: "Resources")
let set = build.appending(path: "AppIcon.iconset")
let fm = FileManager.default
let icons = resources.appending(path: "ThemeIcons")
for url in [resources, set, icons] {
  try fm.createDirectory(at: url, withIntermediateDirectories: true)
}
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
func cutout(_ input: URL, monochrome: Bool = false) throws -> CGImage {
  guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(src, 0, nil), image.width == image.height
  else { throw CocoaError(.fileReadCorruptFile) }
  let side = image.width
  let master = canvas(side)
  master.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
  let rgba = master.data!.assumingMemoryBound(to: UInt8.self)
  // Only the paper connected to the exterior is matte. The enclosed whites and
  // textured lettering stay opaque, including the cream strokes on soft vinyl.
  var visited = [Bool](repeating: false, count: side * side)
  var queue = [0]
  var edge = [Int]()
  visited[0] = true
  func distance(_ index: Int) -> Int {
    let k = index * 4
    return 255 - min(Int(rgba[k]), Int(rgba[k + 1]), Int(rgba[k + 2]))
  }
  while let index = queue.popLast() {
    let x = index % side
    let y = index / side
    let k = index * 4
    let luma = Int(rgba[k])
    if monochrome {
      if luma <= 8 { continue }
      rgba[k + 3] = luma > 235 ? 0 : UInt8(255 - luma)
    } else {
      if distance(index) >= 20 {
        edge.append(index)
        continue
      }
      rgba[k + 3] = 0
    }
    rgba[k] = 0
    rgba[k + 1] = 0
    rgba[k + 2] = 0
    for next in [
      x > 0 ? index - 1 : index, x + 1 < side ? index + 1 : index, y > 0 ? index - side : index,
      y + 1 < side ? index + side : index,
    ] where !visited[next] {
      visited[next] = true
      queue.append(next)
    }
  }
  // Estimate coverage only along the one-pixel outer contour, then subtract the
  // white contribution from premultiplied RGB to avoid a light fringe in the Dock.
  for i in edge where i >= side && i < side * (side - 1) {
    let neighbors = [i - side, i + side, i - 1, i + 1].filter { !visited[$0] }
    let ink = neighbors.map(distance).max() ?? distance(i)
    let matte = max(0, 255 - distance(i) * 255 / ink)
    if matte > 0 {
      for c in 0..<4 { rgba[i * 4 + c] = UInt8(max(0, Int(rgba[i * 4 + c]) - matte)) }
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
  return artwork
}
let artwork = try cutout(resources.appending(path: "icon-sk-source.png"), monochrome: true)
func draw(_ size: Int, _ artwork: CGImage = artwork) -> CGImage {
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
func minimalArtwork() -> CGImage {
  let side = 1024
  let c = canvas(side)
  let rect = CGRect(x: 0, y: 0, width: side, height: side)
  let radius = CGFloat(side) * 0.224
  let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

  c.saveGState()
  c.addPath(squircle)
  c.clip()
  let gradient = CGGradient(
    colorsSpace: space,
    colors: [color(0x26262A), color(0x161618)] as CFArray,
    locations: [0, 1])!
  c.drawLinearGradient(
    gradient,
    start: CGPoint(x: 0, y: CGFloat(side)),
    end: CGPoint(x: 0, y: 0),
    options: [])
  c.restoreGState()

  let inset = rect.insetBy(dx: 3, dy: 3)
  let inner = CGPath(
    roundedRect: inset, cornerWidth: radius - 3, cornerHeight: radius - 3, transform: nil)
  c.addPath(inner)
  c.setStrokeColor(color(0xFFFFFF, 0.14))
  c.setLineWidth(6)
  c.strokePath()

  let baseDesc = NSFont.systemFont(ofSize: 440, weight: .bold).fontDescriptor
  let font = (NSFont(descriptor: baseDesc, size: 440) ?? NSFont.boldSystemFont(ofSize: 440)) as CTFont
  let attrs: [CFString: Any] = [
    kCTFontAttributeName: font,
    kCTForegroundColorAttributeName: color(0xF5F5F7),
    kCTKernAttributeName: -20.0,
  ]
  let attributed = CFAttributedStringCreate(nil, "SK" as CFString, attrs as CFDictionary)!
  let line = CTLineCreateWithAttributedString(attributed)
  let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
  let x = (CGFloat(side) - bounds.width) / 2 - bounds.origin.x
  let y = (CGFloat(side) - bounds.height) / 2 - bounds.origin.y
  c.textMatrix = .identity
  c.textPosition = CGPoint(x: x, y: y)
  CTLineDraw(line, c)

  return c.makeImage()!
}

try png(draw(512), icons.appending(path: "inkManga.png"))
for id in ["risograph", "warmInk", "coloredPencil", "gouache", "softVinyl"] {
  let cropped = try cutout(resources.appending(path: "themes/" + id + ".png"))
  try png(draw(512, cropped), icons.appending(path: id + ".png"))
}
try png(draw(512, minimalArtwork()), icons.appending(path: "minimal.png"))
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
