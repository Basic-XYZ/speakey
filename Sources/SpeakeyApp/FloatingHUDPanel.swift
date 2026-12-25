import SpeakeyCore
import SwiftUI

private final class CaretTargetBox: @unchecked Sendable {
  private let lock = NSLock()
  private var origin: CGPoint?
  func set(_ point: CGPoint?) {
    lock.lock()
    origin = point
    lock.unlock()
  }
  func get() -> CGPoint? {
    lock.lock()
    defer { lock.unlock() }
    return origin
  }
}

private struct CaretQuerySnapshot: Sendable {
  let size: CGSize
  let pid: pid_t
  let bundleID: String
  let appName: String
  let screens: [(frame: CGRect, visibleFrame: CGRect)]
}

/// Strictly nonisolated background AX worker:
/// Keeps `FloatingHUDPanel` (`@MainActor` `NSPanel` subclass) 100% off background queues,
/// eliminating Swift 6 SE-0423 `@MainActor` dynamic-isolation traps on GCD timers/blocks.
private enum OffMainCaretWorker {
  static let queue = DispatchQueue(label: "app.speakey.mac.hud.axcaret", qos: .utility)

  static func queryAsync(
    _ snapshot: CaretQuerySnapshot,
    into box: CaretTargetBox,
    completion: (@MainActor @Sendable (CGPoint?) -> Void)? = nil
  ) {
    queue.async {
      let resolved = TextInjector.caretAnchorOrigin(
        pillSize: snapshot.size,
        frontPID: snapshot.pid,
        bundleID: snapshot.bundleID,
        appName: snapshot.appName,
        screens: snapshot.screens
      )
      if let resolved {
        box.set(resolved)
      }
      if let completion {
        Task { @MainActor in
          completion(resolved)
        }
      }
    }
  }
}

final class FloatingHUDPanel: NSPanel {
  private weak var boundSession: Session?
  private let targetBox = CaretTargetBox()
  private var currentOrigin: CGPoint = .zero
  private var pollTask: Task<Void, Never>?
  private var lerpTask: Task<Void, Never>?
  private var fallbackPresentTask: Task<Void, Never>?
  private var presentationGeneration: UInt64 = 0
  private var isRequestedVisible = false

  private var panelSize: CGSize {
    CGSize(width: ComicHUDMetrics.panelWidth, height: ComicHUDMetrics.panelHeight)
  }

  init(_ session: Session) {
    self.boundSession = session
    super.init(
      contentRect: NSRect(
        x: 0, y: 0, width: ComicHUDMetrics.panelWidth, height: ComicHUDMetrics.panelHeight),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isFloatingPanel = true
    isRestorable = false
    restorationClass = nil
    isOpaque = false
    hasShadow = false
    backgroundColor = .clear
    level = .statusBar
    ignoresMouseEvents = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    hidesOnDeactivate = false
    let host = NSHostingView(rootView: Island(session: session).background(Color.clear))
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor.clear.cgColor
    host.layer?.masksToBounds = false
    contentView = host
  }

  override var canBecomeKey: Bool { false }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown, let session = boundSession, session.canDismissOfflineBadge {
      session.dismissBadge()
      return
    }
    super.sendEvent(event)
  }

  func displayIsland(interactive: Bool = false) {
    ignoresMouseEvents = !interactive
    isRequestedVisible = true
    presentationGeneration &+= 1
    let gen = presentationGeneration
    fallbackPresentTask?.cancel()
    fallbackPresentTask = nil
    let trackLive = {
      guard let phase = boundSession?.phase else { return false }
      return phase == .wake || phase == .listening || phase == .polishing
    }()

    if isVisible {
      if trackLive {
        if pollTask == nil { startDualLayerCaretTracking() }
      } else {
        stopDualLayerCaretTracking()
      }
      orderFrontRegardless()
      return
    }

    let snapshot = captureTrackingSnapshot()
    var hasShown = false

    let presentAt: @MainActor (CGPoint) -> Void = { [weak self] pos in
      guard let self, self.isRequestedVisible, self.presentationGeneration == gen, !hasShown else {
        return
      }
      hasShown = true
      self.fallbackPresentTask?.cancel()
      self.fallbackPresentTask = nil
      let safe = self.clampedOrigin(pos)
      self.currentOrigin = safe
      self.setFrameOrigin(safe)
      self.orderFrontRegardless()
      if trackLive {
        self.startDualLayerCaretTracking()
      } else {
        self.stopDualLayerCaretTracking()
      }
    }

    OffMainCaretWorker.queryAsync(snapshot, into: targetBox) { [weak self] resolved in
      guard let self else { return }
      presentAt(resolved ?? self.defaultBottomOrigin())
    }

    // 65ms fallback guarantees zero sluggishness even if a remote AX IPC call stalls.
    fallbackPresentTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      presentAt(self.defaultBottomOrigin())
    }
  }

  func hideIsland() {
    isRequestedVisible = false
    presentationGeneration &+= 1
    fallbackPresentTask?.cancel()
    fallbackPresentTask = nil
    stopDualLayerCaretTracking()
    targetBox.set(nil)
    ignoresMouseEvents = true
    orderOut(nil)
  }

  private func captureTrackingSnapshot() -> CaretQuerySnapshot {
    let front = NSWorkspace.shared.frontmostApplication
    let screens = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
    return CaretQuerySnapshot(
      size: panelSize,
      pid: front?.processIdentifier ?? 0,
      bundleID: front?.bundleIdentifier ?? "",
      appName: front?.localizedName ?? "",
      screens: screens
    )
  }

  func startDualLayerCaretTracking(requireVisible: Bool = true) {
    stopDualLayerCaretTracking()

    pollTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        guard let self, !Task.isCancelled, !requireVisible || self.isVisible else { return }
        OffMainCaretWorker.queryAsync(self.captureTrackingSnapshot(), into: self.targetBox)
      }
    }

    lerpTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        guard let self, !Task.isCancelled, !requireVisible || self.isVisible else { return }
        self.stepMemoryLerp()
      }
    }
  }

  func stopDualLayerCaretTracking() {
    pollTask?.cancel()
    pollTask = nil
    lerpTask?.cancel()
    lerpTask = nil
  }

  private func stepMemoryLerp() {
    guard isVisible else { return }
    guard let rawTarget = targetBox.get() else { return }
    let target = clampedOrigin(rawTarget)
    let dx = target.x - currentOrigin.x
    let dy = target.y - currentOrigin.y
    let dist = hypot(dx, dy)
    guard dist > 0.5 else { return }
    if dist > 260 {
      currentOrigin = target
    } else {
      currentOrigin.x += dx * 0.22
      currentOrigin.y += dy * 0.22
    }
    setFrameOrigin(currentOrigin)
  }

  private func clampedOrigin(_ origin: CGPoint) -> CGPoint {
    let size = panelSize
    let center = CGPoint(x: origin.x + size.width * 0.5, y: origin.y + size.height * 0.5)
    let target = NSScreen.screens.first { $0.frame.contains(center) }
      ?? NSScreen.main ?? NSScreen.screens.first
    guard let vf = target?.visibleFrame else { return origin }
    let maxX = max(vf.minX + 8, vf.maxX - size.width - 8)
    let maxY = max(vf.minY + 12, vf.maxY - size.height - 12)
    return CGPoint(
      x: max(vf.minX + 8, min(origin.x, maxX)),
      y: max(vf.minY + 12, min(origin.y, maxY))
    )
  }

  private func defaultBottomOrigin() -> CGPoint {
    let target = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
      ?? NSScreen.main ?? NSScreen.screens.first
    guard let screen = target?.visibleFrame else { return .zero }
    return CGPoint(x: screen.midX - ComicHUDMetrics.panelWidth / 2, y: screen.minY + 34)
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
  fileprivate var minimalLettering: String {
    switch self {
    case .wake: "就绪"
    case .listening: "聆听"
    case .polishing: "润色…"
    case .injected: "已上屏"
    case .offline: "离线"
    }
  }
}

// Only this canvas polls the non-observable bus. No meter samples enter Session.
// When idle on the Home preview (`animate == false`), render a crisp static wave so idle CPU stays 0%.
struct AcousticMatrixView: View {
  let bus: AudioLevelBus, phase: Phase, demo: Bool, color: Color, peakColor: Color
  var minimal = false
  var animate = true
  @State private var origin = Date()

  var body: some View {
    if animate {
      TimelineView(.animation(minimumInterval: 1 / 60.0)) { clock in
        drawCanvas(time: max(0, clock.date.timeIntervalSince(origin)))
      }.onChange(of: phase) { origin = Date() }.accessibilityHidden(true)
    } else {
      drawCanvas(time: 0.4).accessibilityHidden(true)
    }
  }

  private func drawCanvas(time: TimeInterval) -> some View {
    let levels = bus.read()
    return Canvas { ctx, actual in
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
          let height = 4 + min(1, level) * (size.height - (minimal ? 12 : 14))
          let x = (i + 0.5) * pitch
          let barWidth = minimal ? pitch * 0.46 : pitch * 0.66
          let rect = CGRect(
            x: x - barWidth / 2, y: mid.y - height / 2, width: barWidth, height: height)
          ctx.fill(
            Path(roundedRect: rect, cornerRadius: minimal ? barWidth / 2 : 1.4),
            with: .color(color.opacity(minimal ? (0.45 + 0.55 * min(1, level)) : 1)))
          if !minimal && level > 0.30 {
            let peak = CGRect(
              x: rect.minX, y: rect.minY - 4 - 1.5 * abs(sin(time * 11 + i)), width: rect.width,
              height: 2.3)
            ctx.fill(Path(peak), with: .color(peakColor))
          }
        }
      case .polishing:
        if minimal {
          let cursor = (time * 12).truncatingRemainder(dividingBy: 16)
          for column in 0..<16 {
            let x = Double(column)
            let power = exp(-pow(x - cursor, 2) / 6)
            let h = 4.5 + power * 13
            let barW = pitch * 0.42
            let rect = CGRect(x: (x + 0.5) * pitch - barW / 2, y: mid.y - h / 2, width: barW, height: h)
            ctx.fill(
              Path(roundedRect: rect, cornerRadius: barW / 2),
              with: .color(color.opacity(0.24 + 0.76 * power)))
          }
        } else {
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
        }
      case .wake, .injected, .offline:
        if minimal {
          if phase == .injected {
            var check = Path()
            check.move(to: CGPoint(x: mid.x - 13, y: mid.y + 1))
            check.addLine(to: CGPoint(x: mid.x - 3, y: mid.y + 10))
            check.addLine(to: CGPoint(x: mid.x + 15, y: mid.y - 10))
            ctx.stroke(
              check, with: .color(color),
              style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
          } else {
            let pulse = phase == .wake ? 1 + 0.16 * sin(time * 12) : 1
            for offset in [-1, 0, 1] {
              let r: CGFloat = (offset == 0 ? 4.5 : 3.2) * pulse
              let cx = mid.x + CGFloat(offset) * 16
              let dot = CGRect(x: cx - r, y: mid.y - r, width: r * 2, height: r * 2)
              ctx.fill(
                Path(ellipseIn: dot),
                with: .color(color.opacity(phase == .offline ? 0.45 : (offset == 0 ? 0.92 : 0.42))))
            }
          }
        } else {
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
    }
  }
}

/// Compact 4-bar animated voice indicator shown on the right end of the capsule
/// once live streaming caption text appears (matching Doubao's sleek `[ 渐隐文字  ||| ]` rhythm).
private struct MiniVoiceBarsView: View {
  let bus: AudioLevelBus
  let phase: Phase
  let demo: Bool
  let color: Color
  let peakColor: Color
  var animate = true
  @State private var origin = Date()

  var body: some View {
    if animate {
      TimelineView(.animation(minimumInterval: 1 / 60.0)) { clock in
        drawBars(time: max(0, clock.date.timeIntervalSince(origin)))
      }.accessibilityHidden(true)
    } else {
      drawBars(time: 0.35).accessibilityHidden(true)
    }
  }

  private func drawBars(time: TimeInterval) -> some View {
    let levels = bus.read()
    let bins = [2, 5, 9, 12]
    return Canvas { ctx, size in
      let count = 4
      let barWidth = max(2.2, size.width * 0.165)
      let totalBarsWidth = barWidth * CGFloat(count)
      let gap = max(1.5, (size.width - totalBarsWidth) / CGFloat(count - 1))
      let midY = size.height / 2

      for idx in 0..<count {
        let x = CGFloat(idx) * (barWidth + gap)
        let ratio: Double
        if phase == .polishing {
          let wave = 0.5 + 0.5 * sin(time * 9.5 - Double(idx) * 0.95)
          ratio = 0.28 + 0.62 * wave
        } else if demo {
          let wave =
            0.48 + 0.34 * sin(time * 7.4 + Double(idx) * 1.15)
            + 0.18 * cos(time * 11.2 - Double(idx) * 0.8)
          ratio = min(1, max(0.22, wave))
        } else {
          let raw = Double(levels[bins[idx]])
          let centerBoost = (idx == 1 || idx == 2) ? 1.18 : 0.92
          ratio = min(1, max(0.20, raw * centerBoost))
        }
        let h = max(3.6, size.height * (0.24 + 0.76 * ratio))
        let rect = CGRect(x: x, y: midY - h / 2, width: barWidth, height: h)
        let barColor = (ratio > 0.68 || (phase == .polishing && idx == 1)) ? peakColor : color
        ctx.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(barColor))
      }
    }
  }
}

/// Doubao-style single-line streaming caption view:
/// - Grows naturally left-to-right while text fits inside `slotWidth` (`C⁰` zero-jump transition).
/// - Once text exceeds `slotWidth`, pins the newest spoken syllable flush to the trailing edge
///   (right next to the mini waveform) and dissolves older prefix characters with a smooth left-edge fade mask.
private struct LiveCaptionMarqueeView: View {
  let text: String
  let compact: Bool
  let slotWidth: CGFloat

  private var fontSize: CGFloat { compact ? 12.2 : 17.0 }

  var body: some View {
    let tailSlice = text.count > 48 ? String(text.suffix(48)) : text
    let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    let measuredWidth = ceil((tailSlice as NSString).size(withAttributes: [.font: font]).width)
    let overflows = measuredWidth > slotWidth - 2

    Color.clear
      .frame(width: slotWidth, height: compact ? 20 : 30)
      .overlay(alignment: overflows ? .trailing : .leading) {
        Text(tailSlice)
          .font(.system(size: fontSize, weight: .semibold, design: .rounded))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
      .clipped()
      .mask {
        if overflows {
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0.0),
              .init(color: .black.opacity(0.38), location: 0.13),
              .init(color: .black, location: 0.30),
              .init(color: .black, location: 1.0),
            ],
            startPoint: .leading,
            endPoint: .trailing
          )
        } else {
          Color.black
        }
      }
  }
}

struct SpeechBubble: View {
  typealias M = ComicHUDMetrics
  let session: Session
  var compact = false
  var body: some View {
    let p = session.palette
    let phase = session.phase ?? .listening
    let shouldAnimate = compact || session.phase != nil || session.demo
    let caption = session.liveCaption
    let showLiveCaption =
      !caption.isEmpty && (phase == .listening || phase == .polishing)
    let bubbleWidth: CGFloat =
      compact ? (showLiveCaption ? M.liveBodyWidth : M.bodyWidth) : 304
    let bubbleHeight: CGFloat = compact ? M.bodyHeight : 62

    Group {
      if showLiveCaption {
        let hPad: CGFloat = compact ? 11 : 18
        let gap: CGFloat = compact ? 8 : 12
        let barsW: CGFloat = compact ? M.liveWaveWidth : 34
        let barsH: CGFloat = compact ? M.liveWaveHeight : 24
        let slotWidth = max(40, bubbleWidth - hPad * 2 - gap - barsW)
        HStack(spacing: gap) {
          LiveCaptionMarqueeView(text: caption, compact: compact, slotWidth: slotWidth)
          MiniVoiceBarsView(
            bus: session.capture.bus, phase: phase, demo: session.preview,
            color: p.accent, peakColor: p.peak, animate: shouldAnimate
          )
          .frame(width: barsW, height: barsH)
        }
        .padding(.horizontal, hPad)
      } else {
        HStack(spacing: compact ? 9 : 15) {
          if p.isMinimal {
            Text(phase == .offline ? "LOCAL" : session.scope.rawValue)
              .font(.system(size: compact ? 9 : 11, weight: .semibold, design: .monospaced))
              .frame(width: compact ? 36 : 52, height: compact ? 18 : 24)
              .foregroundStyle(p.stampInk)
              .background(p.stamp, in: Capsule(style: .continuous))
            AcousticMatrixView(
              bus: session.capture.bus, phase: phase, demo: session.preview, color: p.accent,
              peakColor: p.peak, minimal: true, animate: shouldAnimate
            )
            .frame(width: compact ? M.waveWidth : 136, height: compact ? M.waveHeight : 42)
            Text(session.phase == nil && !compact ? "预览" : phase.minimalLettering)
              .font(.system(size: compact ? 10 : 13, weight: .medium))
              .foregroundStyle(p.sub)
              .lineLimit(1).fixedSize().frame(width: compact ? 32 : 48)
          } else {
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
              peakColor: p.peak, animate: shouldAnimate
            )
            .frame(width: compact ? M.waveWidth : 136, height: compact ? M.waveHeight : 42)
            Text(session.phase == nil && !compact ? "预览" : phase.lettering)
              .font(.system(size: compact ? 10 : 15, weight: .black, design: .monospaced)).italic()
              .lineLimit(1).fixedSize().frame(width: compact ? 30 : 50)
          }
        }
      }
    }
    .frame(width: bubbleWidth, height: bubbleHeight)
    .padding(.bottom, p.isMinimal ? 0 : (compact ? M.tail : 13))
    .comicBubble(
      p, fill: p.card, tail: compact ? M.tail : 13, width: compact ? M.outline : 2.5,
      offset: compact ? M.offset : 4
    )
    .animation(.spring(duration: 0.24, bounce: 0.16), value: showLiveCaption)
    .foregroundStyle(p.ink).accessibilityElement(children: .combine)
  }
}
struct AutoLearnToastView: View {
  let session: Session, term: Term
  var body: some View {
    let p = session.palette
    HStack(spacing: 6) {
      Text((p.isMinimal ? "已记住 · " : "✦ 学会啦 · ") + term.label).lineLimit(1).truncationMode(.middle)
      if term.pending {
        Button {
          session.resolve(term, confirm: true)
        } label: {
          Text("确认").foregroundStyle(p.accentInk).padding(.horizontal, 5).frame(height: 18)
            .background(p.accent, in: RoundedRectangle(cornerRadius: p.isMinimal ? 9 : 3))
        }.fixedSize()
      }
      Button {
        session.resolve(term, confirm: false)
      } label: {
        Text("撤销").foregroundStyle(term.pending ? p.ink : p.accentInk)
          .padding(.horizontal, term.pending ? 0 : 5).frame(height: 18)
          .background(
            term.pending ? Color.clear : p.accent,
            in: RoundedRectangle(cornerRadius: p.isMinimal ? 9 : 3))
      }.fixedSize()
    }.font(.system(size: 10, weight: p.isMinimal ? .semibold : .bold)).padding(.horizontal, 10)
      .frame(height: 30)
      .padding(.bottom, p.isMinimal ? 0 : 6).comicBubble(p, fill: p.card, tail: 6, width: 1.9, offset: 2.75)
      .frame(maxWidth: 204)
  }
}
struct Island: View {
  let session: Session
  @State private var visible = false
  var body: some View {
    let p = session.palette
    let mode = session.phase
    let hasCaption = !session.liveCaption.isEmpty
    VStack(spacing: 3) {
      if let term = session.learned {
        AutoLearnToastView(session: session, term: term)
      } else {
        SpeechBubble(session: session, compact: true)
        if mode == .offline || (mode == .polishing && !hasCaption) {
          Text(mode == .offline ? session.localMessage : "正在整理表达…")
            .font(.system(size: 10, weight: p.isMinimal ? .medium : .bold)).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 9).frame(height: 21).padding(.bottom, p.isMinimal ? 0 : 5)
            .comicBubble(p, fill: p.card, tail: 5, width: 1.8, offset: 2.5).frame(maxWidth: 184)
            .offset(x: p.isMinimal ? 0 : 6)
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
