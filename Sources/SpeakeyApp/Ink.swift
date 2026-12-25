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
  let id: ThemeID
  let light: Bool
  let stamp, stampInk, highlight, peak: Color
  var isMinimal: Bool { id.isMinimal }
  init(_ prefs: Preferences) { self.init(prefs.themeID, light: prefs.light) }
  init(_ id: ThemeID, light: Bool = false) {
    self.id = id
    self.light = !id.supportsAppearanceToggle || light
    let t = id.palette(light: light)
    stamp = Color(rgb: t.stamp)
    stampInk = Color(rgb: t.stampInk)
    highlight = Color(rgb: t.highlight)
    peak = Color(rgb: t.peak)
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

// Shared material rendering for the console, HUD, and toasts.
extension View {
  func inkPanel(
    _ p: Palette, fill: Color, radius: CGFloat = 12, width: CGFloat = 2, offset: CGFloat = 4,
    stroke: Color? = nil
  ) -> some View {
    let rounding = p.id == .softVinyl ? (radius >= 12 ? 18 : min(11, radius + 3)) : radius
    let outline = RoundedRectangle(cornerRadius: rounding, style: .continuous)
    let thickness: CGFloat =
      p.isMinimal
      ? (stroke == nil ? min(1, width) : min(1.5, width))
      : (p.id == .softVinyl && stroke == nil ? min(1.05, width) : width)
    return background {
      ZStack {
        MaterialShadow(p: p, shape: outline, offset: offset)
        outline.fill(fill)
      }
    }.overlay {
      if width > 0 {
        outline.strokeBorder(stroke ?? p.line, lineWidth: thickness).allowsHitTesting(false)
        Finish(p: p, shape: outline).allowsHitTesting(false)
      }
    }
  }
  func card(_ p: Palette) -> some View {
    padding(17).frame(maxWidth: .infinity, alignment: .leading).inkPanel(p, fill: p.card)
  }
  @ViewBuilder func comicBubble(
    _ p: Palette, fill: Color, tail: CGFloat = 13, width: CGFloat = 2.5, offset: CGFloat = 4
  ) -> some View {
    if p.isMinimal {
      let pill = Capsule(style: .circular)
      background {
        pill.fill(fill)
          .shadow(
            color: p.shadow.opacity(p.light ? 0.11 : 0.45),
            radius: max(5, offset * 2.4), x: 0, y: max(2, offset * 0.85))
        pill.strokeBorder(p.line, lineWidth: 1)
      }
    } else {
      let bubble = ComicBubbleShape(tail: tail, soft: p.id == .softVinyl)
      background {
        MaterialShadow(p: p, shape: bubble, offset: offset)
        bubble.fill(fill)
        bubble.stroke(
          p.line, style: StrokeStyle(lineWidth: p.id == .softVinyl ? 1.2 : width, lineJoin: .round))
        Finish(p: p, shape: bubble).allowsHitTesting(false)
      }
    }
  }
}
struct PrintDots: View {
  let color: Color
  var step: CGFloat = 7
  var diameter: CGFloat = 1.7
  var body: some View {
    Canvas { context, size in
      var dots = Path()
      var row = 0
      for y in stride(from: CGFloat(0), to: size.height, by: step) {
        for x in stride(
          from: row.isMultiple(of: 2) ? CGFloat(0) : step / 2, to: size.width, by: step)
        {
          dots.addEllipse(in: CGRect(x: x, y: y, width: diameter, height: diameter))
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
    if p.isMinimal {
      let clean = title.replacingOccurrences(of: "!", with: "")
      Text(clean).font(.system(size: 10.5, weight: .semibold)).tracking(0.6)
        .foregroundStyle(p.stampInk).padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(p.stamp, in: Capsule(style: .continuous))
        .accessibilityHidden(true)
    } else {
      Text(title).font(.system(size: 12, weight: .black, design: .rounded)).italic().tracking(0.7)
        .foregroundStyle(p.stampInk).padding(.horizontal, 9).padding(.vertical, 5)
        .inkPanel(p, fill: p.stamp, radius: 3, width: 1.5, offset: 2)
        .rotationEffect(.degrees(-3)).accessibilityHidden(true)
    }
  }
}
struct ComicBubbleShape: Shape {
  let tail: CGFloat
  var soft = false
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height - tail
    let r = soft ? h / 2 : min(17, h / 2)
    let x = max(r + 3, w * 0.19)
    var shape = Path()
    shape.move(to: .init(x: r, y: 0))
    shape.addLine(to: .init(x: w - r, y: 0))
    shape.addQuadCurve(to: .init(x: w, y: r), control: .init(x: w, y: 0))
    shape.addLine(to: .init(x: w, y: h - r))
    shape.addQuadCurve(to: .init(x: w - r, y: h), control: .init(x: w, y: h))
    shape.addLine(to: .init(x: x + tail * 1.5, y: h))
    if soft {
      shape.addQuadCurve(
        to: .init(x: x - tail * 0.4, y: h + tail), control: .init(x: x + tail * 0.5, y: h + tail))
      shape.addQuadCurve(to: .init(x: x, y: h), control: .init(x: x, y: h + tail * 0.4))
    } else {
      shape.addLine(to: .init(x: x - tail * 0.55, y: h + tail))
      shape.addLine(to: .init(x: x, y: h))
    }
    shape.addLine(to: .init(x: r, y: h))
    shape.addQuadCurve(to: .init(x: 0, y: h - r), control: .init(x: 0, y: h))
    shape.addLine(to: .init(x: 0, y: r))
    shape.addQuadCurve(to: .init(x: r, y: 0), control: .init(x: 0, y: 0))
    shape.closeSubpath()
    return shape.offsetBy(dx: rect.minX, dy: rect.minY)
  }
}
