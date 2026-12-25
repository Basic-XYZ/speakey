import AppKit
import SpeakeyCore
import SwiftUI

private enum PaperGrainCache {
  private static let lock = NSLock()
  private nonisolated(unsafe) static var tiles = [String: NSImage]()

  static func tile(color: Color, density: Int) -> NSImage {
    let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.black.withAlphaComponent(0.1)
    let r = Int((nsColor.redComponent * 255).rounded())
    let g = Int((nsColor.greenComponent * 255).rounded())
    let b = Int((nsColor.blueComponent * 255).rounded())
    let a = Int((nsColor.alphaComponent * 255).rounded())
    let key = "\(r)_\(g)_\(b)_\(a)_\(density)"
    lock.lock()
    if let cached = tiles[key] {
      lock.unlock()
      return cached
    }
    lock.unlock()

    let tileSide: CGFloat = 128
    let image = NSImage(size: NSSize(width: tileSide, height: tileSide), flipped: false) { rect in
      guard let cg = NSGraphicsContext.current?.cgContext else { return false }
      var seed: UInt64 = 321 ^ UInt64(max(1, density))
      func random() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(seed >> 32) / 4_294_967_296
      }
      let path = CGMutablePath()
      let count = max(32, min(700, Int(rect.width * rect.height / CGFloat(max(8, density)))))
      for _ in 0..<count {
        let x = random() * rect.width
        let y = random() * rect.height
        path.move(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: x + 0.7 + random() * 2, y: y + random() * 1.6 - 0.8))
      }
      cg.addPath(path)
      cg.setStrokeColor(nsColor.cgColor)
      cg.setLineWidth(0.65)
      cg.strokePath()
      return true
    }

    lock.lock()
    if tiles.count > 48 { tiles.removeAll() }
    tiles[key] = image
    lock.unlock()
    return image
  }
}

// Pre-rendered repeating tile: <0.2ms GPU blit instead of drawing 27,000+ strokes on every redraw.
struct PaperGrain: View {
  let color: Color
  var density = 55
  var body: some View {
    Image(nsImage: PaperGrainCache.tile(color: color, density: density))
      .resizable(resizingMode: .tile)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

struct Hatch: View {
  let color: Color
  var step: CGFloat = 5
  var body: some View {
    Canvas { context, size in
      var lines = Path()
      for x in stride(from: -size.height, to: size.width, by: step) {
        lines.move(to: .init(x: x, y: size.height))
        lines.addLine(to: .init(x: x + size.height, y: 0))
      }
      context.stroke(lines, with: .color(color), lineWidth: 1.35)
    }.allowsHitTesting(false)
  }
}

struct ThemePaper: View {
  let p: Palette
  var preview = false
  var body: some View {
    ZStack {
      p.base
      switch p.id {
      case .inkManga:
        PrintDots(color: preview ? p.line.opacity(0.14) : p.dot, step: preview ? 6 : 7)
      case .risograph:
        PrintDots(color: p.dot, step: 9, diameter: 2.5)
        PrintDots(color: p.shadow.opacity(0.12), step: 9, diameter: 2).offset(x: 2, y: 1)
        PaperGrain(color: p.ink.opacity(0.18), density: 39)
      case .warmInk:
        PaperGrain(color: p.ink.opacity(0.11), density: 32)
        if preview { Hatch(color: p.highlight.opacity(0.25), step: 9) }
      case .coloredPencil:
        Canvas { ctx, size in
          var ruled = Path()
          for y in stride(from: CGFloat(10), to: size.height, by: 18) {
            ruled.move(to: .init(x: 0, y: y))
            ruled.addLine(to: .init(x: size.width, y: y))
          }
          ctx.stroke(ruled, with: .color(p.accent.opacity(0.28)), lineWidth: 0.9)
          ctx.fill(
            Path(CGRect(x: preview ? 36 : 210, y: 0, width: 1, height: size.height)),
            with: .color(p.stamp.opacity(0.32)))
        }
        PaperGrain(color: p.ink.opacity(0.09))
      case .gouache:
        EllipticalGradient(
          colors: [p.shadow.opacity(0.48), p.shadow.opacity(0.18), .clear],
          center: .init(x: 0.58, y: 0.27), startRadiusFraction: 0, endRadiusFraction: 0.67)
        PaperGrain(color: p.ink.opacity(0.11), density: 25)
      case .softVinyl:
        LinearGradient(
          colors: [p.card.opacity(0.38), .clear, p.shadow.opacity(0.06)], startPoint: .top,
          endPoint: .bottom)
      case .minimal:
        EmptyView()
      }
    }.clipped().allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct MaterialShadow<S: Shape>: View {
  let p: Palette, shape: S, offset: CGFloat
  var body: some View {
    if offset > 0 {
      switch p.id {
      case .inkManga: shape.fill(p.shadow).offset(x: offset, y: offset)
      case .risograph:
        shape.fill(p.shadow).offset(x: min(offset, 3), y: min(offset, 3))
      case .warmInk:
        Hatch(color: p.shadow, step: 4).clipShape(shape).offset(x: offset, y: offset)
      case .coloredPencil:
        Hatch(color: p.shadow.opacity(0.84), step: 3).clipShape(shape).offset(x: offset, y: offset)
        shape.stroke(p.line.opacity(0.42), lineWidth: 0.85).offset(x: 1.3, y: 1.1)
      case .gouache:
        shape.fill(p.shadow.opacity(0.54)).offset(x: offset * 0.65, y: offset)
      case .softVinyl:
        shape.fill(p.shadow.opacity(0.24)).blur(radius: offset * 0.75).offset(y: offset * 0.85)
        shape.fill(p.shadow.opacity(0.14)).offset(y: offset * 0.58)
      case .minimal:
        shape.fill(p.shadow.opacity(p.light ? 0.045 : 0.22))
          .blur(radius: max(1.5, offset * 1.15))
          .offset(y: max(0.8, offset * 0.35))
      }
    }
  }
}

struct Finish<S: Shape>: View {
  let p: Palette, shape: S
  var body: some View {
    switch p.id {
    case .coloredPencil:
      shape.stroke(
        p.ink.opacity(0.43),
        style: StrokeStyle(lineWidth: 0.75, lineCap: .round, dash: [8, 2, 16, 1, 12, 3])
      ).offset(x: 0.8, y: 1)
      PaperGrain(color: p.ink.opacity(0.09), density: 24).clipShape(shape)
    case .gouache:
      PaperGrain(color: p.line.opacity(0.19), density: 9).mask(shape.stroke(lineWidth: 6))
      shape.stroke(p.line.opacity(0.32), style: StrokeStyle(lineWidth: 0.85, dash: [9, 2, 4, 3]))
        .offset(x: 0.5, y: -0.8)
    case .risograph:
      PaperGrain(color: p.line.opacity(0.085), density: 32).clipShape(shape)
    default: EmptyView()
    }
  }
}
