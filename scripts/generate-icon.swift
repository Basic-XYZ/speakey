#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// One normalized 1024-unit grid, with the optical bounds of a macOS app icon.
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
func plate(_ margin: CGFloat, _ exponent: CGFloat) -> CGPath {
  let radius = 512 - margin
  let path = CGMutablePath()
  func axis(_ x: CGFloat) -> CGFloat { 512 + radius * (x < 0 ? -1 : 1) * pow(abs(x), 2 / exponent) }
  for i in 0..<720 {
    let angle = CGFloat(i) * CGFloat.pi / 360
    let point = CGPoint(x: axis(cos(angle)), y: axis(sin(angle)))
    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
  }
  path.closeSubpath()
  return path
}
func gradient(_ c: CGContext, _ path: CGPath, _ colors: [CGColor]) {
  c.saveGState()
  c.addPath(path)
  c.clip()
  let bounds = path.boundingBox
  c.drawLinearGradient(
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!,
    start: CGPoint(x: 512, y: bounds.maxY), end: CGPoint(x: 512, y: bounds.minY), options: [])
  c.restoreGState()
}
func matrix(_ c: CGContext, side: Int, template: Bool = false) {
  let small = side <= 16
  let heights = small ? [1, 3, 5, 3, 1] : [1, 3, 5, 3, 5, 3, 1]
  let middle = heights.count / 2
  let pitch: CGFloat = template ? 139 : (small ? 128 : 88)
  for (index, height) in heights.enumerated() {
    let column = index - middle
    for row in (-height / 2)...(height / 2) {
      let distance = CGFloat(abs(column))
      let diameter: CGFloat =
        template ? 108 : (small ? 78 : (side <= 32 ? 64 : 59 - distance * 1.5))
      let center: CGFloat = small ? 480 : 512
      let rect = CGRect(
        x: center + CGFloat(column) * pitch - diameter / 2,
        y: center + CGFloat(row) * pitch - diameter / 2, width: diameter, height: diameter)
      let dot = CGPath(ellipseIn: rect, transform: nil)
      if template || small {
        c.setFillColor(template ? color(0x000000) : color(0xFFFFFF))
        c.addPath(dot)
        c.fillPath()
      } else {
        let alpha = 1 - 0.033 * distance * distance - 0.03 * CGFloat(abs(row))
        c.saveGState()
        c.setShadow(
          offset: .zero, blur: 17 * CGFloat(side) / 1024, color: color(0xBBD8FF, 0.20 * alpha))
        c.setFillColor(color(0xDFEDFF, alpha * 0.32))
        c.addPath(dot)
        c.fillPath()
        c.restoreGState()
        gradient(c, dot, [color(0xFFFFFF, alpha), color(0xEDF4FC, alpha), color(0xC3D0E1, alpha)])
      }
    }
  }
}
func draw(_ size: Int) -> CGImage {
  let c = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let scale = CGFloat(size) / 1024
  c.scaleBy(x: scale, y: scale)
  let outer = plate(100, 4.6)
  c.saveGState()
  c.setShadow(
    offset: CGSize(width: 0, height: -13 * scale), blur: 22 * scale, color: color(0x03070F, 0.42))
  c.addPath(outer)
  c.setFillColor(color(0x0A0C10))
  c.fillPath()
  c.restoreGState()
  gradient(c, outer, [color(0x6C7687), color(0x222936), color(0x080B10)])
  gradient(c, plate(103, 4.6), [color(0x1E2430), color(0x141923), color(0x0A0C10)])
  if size >= 32 {
    gradient(c, plate(163, 4.35), [color(0x070A10), color(0x0A0D13), color(0x404856)])
    gradient(c, plate(168, 4.35), [color(0x090D14), color(0x121720), color(0x0A0D13)])
    gradient(c, plate(176, 4.35), [color(0x313846), color(0x1A202B), color(0x10141C)])
    gradient(c, plate(179, 4.35), [color(0x1E2430), color(0x161B25), color(0x10141B)])
  }
  matrix(c, side: size)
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
      try png(image, build.appending(path: "appicon-preview.png"))
    }
  }
}
let utility = Process()
utility.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
utility.arguments = ["-c", "icns", set.path, "-o", resources.appending(path: "AppIcon.icns").path]
try utility.run()
utility.waitUntilExit()
guard utility.terminationStatus == 0 else { exit(utility.terminationStatus) }
let menu = CGContext(
  data: nil, width: 36, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: space,
  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
menu.scaleBy(x: 36.0 / 1024, y: 36.0 / 1024)
matrix(menu, side: 36, template: true)
try png(menu.makeImage()!, resources.appending(path: "MenuTemplate.png"))
