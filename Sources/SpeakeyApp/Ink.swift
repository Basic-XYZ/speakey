import SpeakeyCore
import SwiftUI

extension Color {
  init(rgb: Int) {
    self.init(
      .sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }
}
struct Palette {
  let base, side, card, raised, ink, sub, line, accent, accentInk, input, shadow, dot: Color
  init(_ prefs: Preferences) {
    let t = prefs.light ? SpeakeyTheme.light : .dark
    base = Color(rgb: t.base)
    side = Color(rgb: t.side)
    card = Color(rgb: t.card)
    raised = Color(rgb: t.raised)
    ink = Color(rgb: t.text)
    sub = Color(rgb: t.secondary)
    line = Color(rgb: t.border).opacity(t.lineOpacity)
    accent = Color(rgb: t.accent)
    accentInk = Color(rgb: t.accentInk)
    input = Color(rgb: t.input)
    shadow = Color(rgb: t.shadow)
    dot = Color(rgb: t.border).opacity(t.dotOpacity)
  }
}

// Use offset shapes instead of a blurred SwiftUI shadow so panels print sharp at both scales.
extension View {
  func inkPanel(
    _ p: Palette, fill: Color, radius: CGFloat = 12, width: CGFloat = 2, offset: CGFloat = 4,
    stroke: Color? = nil
  ) -> some View {
    let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return background {
      ZStack {
        if offset > 0 { outline.fill(p.shadow).offset(x: offset, y: offset) }
        outline.fill(fill)
      }
    }.overlay {
      if width > 0 {
        outline.strokeBorder(stroke ?? p.line, lineWidth: width).allowsHitTesting(false)
      }
    }
  }
  func card(_ p: Palette) -> some View {
    padding(17).frame(maxWidth: .infinity, alignment: .leading).inkPanel(p, fill: p.card)
  }
  func comicBubble(
    _ p: Palette, fill: Color, tail: CGFloat = 13, width: CGFloat = 2.5, offset: CGFloat = 4
  ) -> some View {
    let bubble = ComicBubbleShape(tail: tail)
    return background {
      bubble.fill(p.shadow).offset(x: offset, y: offset)
      bubble.fill(fill)
      bubble.stroke(p.line, style: StrokeStyle(lineWidth: width, lineJoin: .round))
    }
  }
}
struct PrintDots: View {
  let color: Color
  var step: CGFloat = 7
  var body: some View {
    Canvas { context, size in
      var dots = Path()
      var row = 0
      for y in stride(from: CGFloat(0), to: size.height, by: step) {
        for x in stride(
          from: row.isMultiple(of: 2) ? CGFloat(0) : step / 2, to: size.width, by: step)
        {
          dots.addEllipse(in: CGRect(x: x, y: y, width: 1.7, height: 1.7))
        }
        row += 1
      }
      context.fill(dots, with: .color(color))
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}
struct InkStamp: View {
  let title: String, p: Palette
  var body: some View {
    Text(title).font(.system(size: 12, weight: .black, design: .rounded)).italic().tracking(0.7)
      .foregroundStyle(p.accentInk).padding(.horizontal, 9).padding(.vertical, 5)
      .inkPanel(p, fill: p.accent, radius: 3, width: 1.5, offset: 2)
      .rotationEffect(.degrees(-3)).accessibilityHidden(true)
  }
}
struct ComicBubbleShape: Shape {
  let tail: CGFloat
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height - tail
    let r = min(17, h / 2)
    let x = max(r + 3, w * 0.19)
    var shape = Path()
    shape.move(to: .init(x: r, y: 0))
    shape.addLine(to: .init(x: w - r, y: 0))
    shape.addQuadCurve(to: .init(x: w, y: r), control: .init(x: w, y: 0))
    shape.addLine(to: .init(x: w, y: h - r))
    shape.addQuadCurve(to: .init(x: w - r, y: h), control: .init(x: w, y: h))
    shape.addLine(to: .init(x: x + tail * 1.5, y: h))
    shape.addLine(to: .init(x: x - tail * 0.55, y: h + tail))
    shape.addLine(to: .init(x: x, y: h))
    shape.addLine(to: .init(x: r, y: h))
    shape.addQuadCurve(to: .init(x: 0, y: h - r), control: .init(x: 0, y: h))
    shape.addLine(to: .init(x: 0, y: r))
    shape.addQuadCurve(to: .init(x: r, y: 0), control: .init(x: 0, y: 0))
    shape.closeSubpath()
    return shape.offsetBy(dx: rect.minX, dy: rect.minY)
  }
}
