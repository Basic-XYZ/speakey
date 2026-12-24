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
  let base, side, card, raised, ink, sub, line, accent, accentInk, input: Color
  init(_ prefs: Preferences) {
    let t = prefs.light ? SpeakeyTheme.light : .dark
    base = Color(rgb: t.base)
    side = Color(rgb: t.side)
    card = Color(rgb: t.card)
    raised = Color(rgb: t.raised)
    ink = Color(rgb: t.text)
    sub = Color(rgb: t.secondary)
    line = Color(rgb: t.border).opacity(0.11)
    accent = Color(rgb: t.accent)
    accentInk = Color(rgb: t.accentInk)
    input = Color(rgb: t.input)
  }
}
struct AcousticMatrixView: View {
  let bus: AudioLevelBus, phase: Phase, demo: Bool, color: Color
  @State private var origin = Date()
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 120.0, paused: phase == .injected)) { clock in
      let t = clock.date.timeIntervalSince(origin)
      let levels = bus.read()
      Canvas { context, size in
        let pitch = size.width / 16
        for x in 0..<16 {
          let d = abs(Double(x) - 7.5)
          let energy =
            demo
            ? 0.48 + 0.26 * sin(t * 5 + d * 1.4) + 0.21 * cos(t * 8 - d * 2.2)
            : Double(levels[x] + levels[15 - x]) * 0.5
          for y in 0..<5 {
            let row = Double(abs(y - 2))
            let power: Double
            switch phase {
            case .wake: power = exp(-pow(d - t * 20, 2) / 5 - row * row)
            case .listening: power = min(1, max(0, energy * 3.4 - row + 0.16))
            case .polishing:
              power =
                exp(
                  -pow(Double(x) - (t * 12).truncatingRemainder(dividingBy: 20) + 2, 2) / 10 - row
                    * row * 1.8) + (y == 2 ? 0.21 : 0)
            case .injected:
              power = (x >= 5 && x <= 7 && y == x - 3 || x > 7 && x <= 11 && y == 11 - x) ? 1 : 0
            case .offline: power = y == 2 ? 0.7 + 0.25 * sin(t * 3 + d) : 0
            }
            let radius = pitch * (0.13 + power * 0.14)
            let rect = CGRect(
              x: (Double(x) + 0.5) * pitch - radius,
              y: size.height / 2 + Double(y - 2) * pitch - radius, width: radius * 2,
              height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.13 + power * 0.87)))
          }
        }
      }
    }.aspectRatio(16 / 5.0, contentMode: .fit).onChange(of: phase) { origin = Date() }
  }
}
struct AutoLearnToastView: View {
  let session: Session, term: Term
  var body: some View {
    HStack {
      Image(systemName: "sparkles")
      Text((session.demo ? "示例 · " : "学到新词 · ") + term.word).lineLimit(1)
      Button("确认") { session.resolve(term, confirm: true) }.chip(session.palette, true)
      Button("撤销") { session.resolve(term, confirm: false) }.foregroundStyle(session.palette.accent)
    }
    .padding(12).background(session.palette.raised, in: Capsule())
  }
}
struct Island: View {
  let session: Session
  @State var visible = false
  var body: some View {
    let p = session.palette
    let mode = session.phase ?? .wake
    let tint = p.accent
    VStack(spacing: 6) {
      if let term = session.learned {
        AutoLearnToastView(session: session, term: term)
      } else {
        HStack(spacing: 16) {
          Text(mode == .offline ? "LOCAL" : session.scope.rawValue).font(
            .system(size: 11, weight: .bold, design: .monospaced)
          ).foregroundStyle(tint)
          AcousticMatrixView(bus: session.capture.bus, phase: mode, demo: session.demo, color: tint)
            .frame(width: 120)
          Text(mode.rawValue).font(.caption).foregroundStyle(p.sub)
        }.padding(.horizontal, 20).padding(.vertical, 10).background {
          Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            let outline = Path(roundedRect: rect, cornerRadius: rect.height / 2)
            context.fill(outline, with: .color(p.side))
            context.stroke(outline, with: .color(p.line), lineWidth: 1)
          }.shadow(color: .black.opacity(0.24), radius: 6, y: 3)
        }
        if mode == .polishing || mode == .offline {
          Text(mode == .offline ? session.localMessage : "正在按语境整理表达").font(.caption).lineLimit(1)
            .padding(7)
            .background(p.card, in: Capsule())
        }
      }
    }.foregroundStyle(p.ink).buttonStyle(.plain).focusEffectDisabled().tint(p.accent).scaleEffect(
      visible ? 1 : 0.65
    ).opacity(
      visible ? 1 : 0
    )
    .offset(y: mode == .injected ? -7 : 0).animation(
      .spring(duration: 0.38, bounce: 0.3), value: visible
    ).animation(.easeOut(duration: 0.25), value: mode)
    .task(id: session.phase) {
      visible = true
      if mode == .injected {
        try? await Task.sleep(for: .milliseconds(485))
        if !Task.isCancelled && session.learned == nil { visible = false }
      }
    }
    .onChange(of: session.learned?.id) { if session.learned != nil { visible = true } }
    .frame(width: 340, height: 144)
  }
}
final class FloatingHUDPanel: NSPanel {
  init(_ session: Session) {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 144),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isOpaque = false
    hasShadow = false
    backgroundColor = .clear
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    let host = NSHostingView(rootView: Island(session: session).background(Color.clear))
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor.clear.cgColor
    host.layer?.masksToBounds = false
    contentView = host
  }
  override var canBecomeKey: Bool { false }
  func displayIsland() {
    if let screen = NSScreen.main?.visibleFrame {
      setFrameOrigin(.init(x: screen.midX - 170, y: screen.minY + 48))
    }
    orderFrontRegardless()
  }
}
