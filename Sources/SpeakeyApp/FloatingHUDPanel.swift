import SpeakeyCore
import SwiftUI

final class FloatingHUDPanel: NSPanel {
  init(_ session: Session) {
    super.init(
      contentRect: NSRect(
        x: 0, y: 0, width: ComicHUDMetrics.panelWidth, height: ComicHUDMetrics.panelHeight),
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
    let target = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
      ?? NSScreen.main ?? NSScreen.screens.first
    if let screen = target?.visibleFrame {
      setFrameOrigin(.init(x: screen.midX - ComicHUDMetrics.panelWidth / 2, y: screen.minY + 48))
    }
    orderFrontRegardless()
  }
}

extension Phase {
  fileprivate var lettering: String {
    switch self {
    case .wake: "啵！"
    case .listening: "聆听!"
    case .polishing: "润色…"
    case .injected: "上屏!"
    case .offline: "离线!"
    }
  }
}

// Only this canvas polls the non-observable bus. No meter samples enter Session.
struct AcousticMatrixView: View {
  let bus: AudioLevelBus, phase: Phase, demo: Bool, color: Color, peakColor: Color
  @State private var origin = Date()
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 120.0)) { clock in
      let time = max(0, clock.date.timeIntervalSince(origin))
      let levels = bus.read()
      Canvas { ctx, actual in
        // Use the same vector geometry at desktop and console scales.
        let size = CGSize(width: 136, height: 42)
        ctx.scaleBy(x: actual.width / size.width, y: actual.height / size.height)
        let mid = CGPoint(x: size.width / 2, y: size.height / 2)
        let pitch = size.width / 16
        switch phase {
        case .listening:
          for index in 0..<16 {
            let i = Double(index)
            let voice = 0.49 + 0.29 * sin(i * 0.92 + time * 6) + 0.14 * cos(i * 2.37 - time * 9)
            let level = demo ? voice : Double(levels[index])
            let height = 4 + min(1, level) * (size.height - 14)
            let x = (i + 0.5) * pitch
            let rect = CGRect(
              x: x - pitch * 0.33, y: mid.y - height / 2, width: pitch * 0.66, height: height)
            ctx.fill(Path(roundedRect: rect, cornerRadius: 1.4), with: .color(color))
            if level > 0.30 {
              let peak = CGRect(
                x: rect.minX, y: rect.minY - 4 - 1.5 * abs(sin(time * 11 + i)), width: rect.width,
                height: 2.3)
              ctx.fill(Path(peak), with: .color(peakColor))
            }
          }
        case .polishing:
          let cursor = (time * 15).truncatingRemainder(dividingBy: 22) - 3
          for column in 0..<16 {
            let x = Double(column)
            let power = exp(-pow(x - cursor, 2) / 7)
            for row in -2...2 {
              let d = Double(abs(row))
              let radius = 0.85 + (row == 0 ? 0.6 : 0) + power * (2.3 - 0.46 * d)
              let dot = CGRect(
                x: (x + 0.5) * pitch - radius, y: mid.y + Double(row) * 7 - radius,
                width: 2 * radius, height: 2 * radius)
              ctx.fill(
                Path(ellipseIn: dot),
                with: .color(
                  (power > 0.65 ? peakColor : color).opacity(
                    min(1, 0.26 + power + (row == 0 ? 0.38 : 0)))))
            }
          }
        case .wake, .injected, .offline:
          let wake = phase == .wake
          let finish = phase == .injected
          let pulse = wake ? 1 + 0.18 * sin(time * 20) : 1
          for dir: CGFloat in [-1, 1] {
            for j in -1...1 {
              let y = CGFloat(j)
              let start = mid.x + dir * (finish ? 30 : 17) * pulse
              let end = mid.x + dir * (mid.x - abs(y) * 10 - 2)
              var ray = Path()
              ray.move(to: .init(x: start, y: mid.y + y * 6 - 1.6))
              ray.addLine(to: .init(x: end, y: mid.y + y * 14))
              ray.addLine(to: .init(x: start, y: mid.y + y * 6 + 1.6))
              ray.closeSubpath()
              ctx.fill(ray, with: .color(color.opacity(phase == .offline ? 0.5 : 1)))
            }
          }
          var mark = Path()
          if finish {
            mark.move(to: .init(x: -22, y: 0))
            mark.addLine(to: .init(x: -14, y: -4))
            mark.addLine(to: .init(x: -6, y: 5))
            mark.addQuadCurve(to: .init(x: 24, y: -19), control: .init(x: 6, y: -10))
            mark.addQuadCurve(to: .init(x: -6, y: 17), control: .init(x: 3, y: 3))
            mark.closeSubpath()
          } else {
            let count = wake ? 16 : 8
            for i in 0..<count {
              let angle = 2 * CGFloat.pi * CGFloat(i) / CGFloat(count)
              let radius: CGFloat = i.isMultiple(of: 2) ? 14 : 6
              let point = CGPoint(x: radius * cos(angle), y: radius * sin(angle))
              if i == 0 { mark.move(to: point) } else { mark.addLine(to: point) }
            }
            mark.closeSubpath()
          }
          ctx.translateBy(x: mid.x, y: mid.y)
          let scale = finish ? 1 + 0.23 * sin(time * 18) * exp(-time * 7) : pulse
          ctx.scaleBy(x: scale, y: scale)
          ctx.fill(mark, with: .color(color))
        }
      }
    }.onChange(of: phase) { origin = Date() }.accessibilityHidden(true)
  }
}

struct SpeechBubble: View {
  typealias M = ComicHUDMetrics
  let session: Session
  var compact = false
  var body: some View {
    let p = session.palette
    let phase = session.phase ?? .listening
    HStack(spacing: compact ? 9 : 15) {
      Text(phase == .offline ? "LOCAL" : session.scope.rawValue)
        .font(.system(size: compact ? 9 : 12, weight: .black, design: .monospaced)).italic()
        .frame(width: compact ? 36 : 54, height: compact ? 17 : 26)
        .foregroundStyle(p.id == .warmInk ? p.stampInk : p.accentInk)
        .inkPanel(
          p, fill: p.id == .warmInk ? p.stamp : p.accent, radius: compact ? 3 : 4,
          width: compact ? 1.2 : 1.8,
          offset: compact ? 1 : 2
        )
        .rotationEffect(.degrees(-3))
      AcousticMatrixView(
        bus: session.capture.bus, phase: phase, demo: session.preview, color: p.accent,
        peakColor: p.peak
      )
      .frame(width: compact ? M.waveWidth : 136, height: compact ? M.waveHeight : 42)
      Text(session.phase == nil && !compact ? "预览" : phase.lettering)
        .font(.system(size: compact ? 10 : 15, weight: .black, design: .monospaced)).italic()
        .lineLimit(1).fixedSize().frame(width: compact ? 30 : 50)
    }
    .frame(width: compact ? M.bodyWidth : 304, height: compact ? M.bodyHeight : 62)
    .padding(.bottom, compact ? M.tail : 13)
    .comicBubble(
      p, fill: p.card, tail: compact ? M.tail : 13, width: compact ? M.outline : 2.5,
      offset: compact ? M.offset : 4
    )
    .foregroundStyle(p.ink).accessibilityElement(children: .combine)
  }
}
struct AutoLearnToastView: View {
  let session: Session, term: Term
  var body: some View {
    let p = session.palette
    HStack(spacing: 6) {
      Text("✦ 学会啦 · " + term.word).lineLimit(1).truncationMode(.middle)
      Button {
        session.resolve(term, confirm: true)
      } label: {
        Text("确认").foregroundStyle(p.accentInk).padding(.horizontal, 5).frame(height: 18)
          .background(p.accent, in: RoundedRectangle(cornerRadius: 3))
      }.fixedSize()
      Button("撤销") { session.resolve(term, confirm: false) }.fixedSize()
    }.font(.system(size: 10, weight: .bold)).padding(.horizontal, 9).frame(height: 30)
      .padding(.bottom, 6).comicBubble(p, fill: p.card, tail: 6, width: 1.9, offset: 2.75).frame(
        maxWidth: 198)
  }
}
struct Island: View {
  let session: Session
  @State private var visible = false
  var body: some View {
    let p = session.palette
    let mode = session.phase
    VStack(spacing: 3) {
      if let term = session.learned {
        AutoLearnToastView(session: session, term: term)
      } else {
        SpeechBubble(session: session, compact: true)
        if mode == .polishing || mode == .offline {
          Text(mode == .offline ? session.localMessage : "正在整理表达…")
            .font(.system(size: 10, weight: .bold)).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 9).frame(height: 21).padding(.bottom, 5)
            .comicBubble(p, fill: p.card, tail: 5, width: 1.8, offset: 2.5).frame(maxWidth: 184)
            .offset(x: 6)
        }
      }
    }.foregroundStyle(p.ink).buttonStyle(.plain).focusEffectDisabled().tint(p.accent)
      .scaleEffect(visible ? 1 : 0.55).opacity(visible ? 1 : 0)
      .offset(y: mode == .injected ? -4 : 0)
      .animation(.spring(duration: 0.32, bounce: 0.3), value: visible)
      .animation(.spring(duration: 0.23, bounce: 0.18), value: mode)
      .task(id: mode) {
        visible = mode != nil || session.learned != nil
        if mode == .injected {
          try? await Task.sleep(for: .milliseconds(480))
          if !Task.isCancelled && session.learned == nil { visible = false }
        }
      }
      .onChange(of: session.learned?.id) { if session.learned != nil { visible = true } }
      .frame(width: ComicHUDMetrics.panelWidth, height: ComicHUDMetrics.panelHeight)
  }
}
