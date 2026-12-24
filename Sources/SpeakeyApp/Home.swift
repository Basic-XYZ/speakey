import SpeakeyCore
import SwiftUI

struct Home: View {
  let s: Session
  var p: Palette { s.palette }
  var body: some View {
    let example = s.history.isEmpty
    let stats = s.statistics
    let days = example ? [540, 940, 760, 1610, 990, 1260, 1842] : stats.daily
    let speed = example ? 132 : stats.wpm
    let familiarity = min(100, s.terms.filter { !$0.pending }.count * 2)
    ViewThatFits {
      HStack { status }
      VStack(alignment: .leading) { status }
    }
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Label("实时试说", systemImage: "waveform").font(.headline)
        Spacer()
        Button("离线预览") { s.simulate(offline: true) }.foregroundStyle(p.sub).disabled(!s.idle)
        Button("模拟试说") { s.simulate() }.chip(p).disabled(!s.idle)
        Button {
          if s.idle { s.begin(inject: false) } else { s.stop() }
        } label: {
          Label(s.idle ? "麦克风试说" : "结束试说", systemImage: s.idle ? "mic.fill" : "stop.fill")
        }.chip(p, true).disabled(s.demo || (!s.idle && !s.recording))
          .padding(.trailing, 10)
      }
      ZStack {
        ThemePaper(p: p, preview: true).clipShape(RoundedRectangle(cornerRadius: 9))
        HStack {
          SpeedMarks(p: p).frame(width: 62, height: 46)
          Spacer()
          SpeedMarks(p: p).frame(width: 62, height: 46).scaleEffect(x: -1)
        }.padding(.horizontal, 14)
        SpeechBubble(session: s)
      }.frame(height: 104)
        .overlay(
          RoundedRectangle(cornerRadius: 9).strokeBorder(
            p.line.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
      Group {
        HStack {
          Text("原话").foregroundStyle(p.sub)
          Text(s.sample.raw).foregroundStyle(p.sub)
        }
        HStack {
          Text("纠偏").foregroundStyle(p.ink)
          Text(s.sample.result).fontWeight(.semibold)
        }
      }.lineLimit(2)
    }.card(p)
    HStack {
      Text("输入效率").font(.headline)
      Spacer()
      Text(example ? "示例数据" : "近 7 日本地记录").font(.caption).foregroundStyle(p.sub)
    }
    HStack(spacing: 12) {
      metric("今日字数", String(days.last!), String(format: "%.1f × 打字速度", Double(speed) / 40))
      metric(
        "近 7 日省时",
        String(max(0, days.reduce(0, +) / 200 - days.reduce(0, +) / max(1, speed * 5))) + " 分钟",
        "\(speed) WPM")
      metric("纠偏命中", example ? "86 次" : "\(stats.corrections) 次", "原话与结果不同")
    }
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 14) {
        Text("7 日产出").font(.headline)
        HStack(alignment: .bottom, spacing: 10) {
          ForEach(0..<7, id: \.self) { i in
            VStack {
              RoundedRectangle(cornerRadius: 3).fill(i == 6 ? p.highlight : p.input)
                .overlay {
                  if i != 6 {
                    PrintDots(color: p.line.opacity(0.52), step: 5).clipShape(
                      RoundedRectangle(cornerRadius: 3))
                  }
                }
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.line, lineWidth: 1.8))
                .frame(height: max(3, 68 * Double(days[i]) / Double(max(1, days.max()!))))
                .help("\(days[i]) 字")
              Text(
                i == 6
                  ? "今天"
                  : Calendar.current.date(byAdding: .day, value: i - 6, to: Date())!.formatted(
                    .dateTime.day())
              ).font(.caption2).lineLimit(1).minimumScaleFactor(0.72).foregroundStyle(p.sub)
            }
          }
        }.frame(height: 92, alignment: .bottom)
      }.card(p)
      VStack(alignment: .leading, spacing: 12) {
        Text("个人化熟悉度").font(.headline)
        Text("\(example && s.terms.isEmpty ? 68:familiarity)%").font(
          .system(size: 26, weight: .black, design: .rounded))
        Meter(ratio: Double(example && s.terms.isEmpty ? 68 : familiarity) / 100, p: p)
        Text("确认常用词，让专有名词更准确").font(.caption).foregroundStyle(p.sub)
      }.frame(height: 122).card(p)
    }
  }
  @ViewBuilder var status: some View {
    Label(
      s.prefs.service.rawValue + " · " + (s.asrTime[s.prefs.service].map { "\($0) ms" } ?? "未测速"),
      systemImage: "antenna.radiowaves.left.and.right"
    ).chip(p)
    Label(s.prefs.main.isEmpty ? "润色已关闭" : s.prefs.main, systemImage: "sparkles").chip(p)
    Label("上下文 · 仅内存", systemImage: "memorychip").chip(p)
  }
  func metric(_ name: String, _ value: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(name).foregroundStyle(p.sub)
      Text(value).font(.system(size: 25, weight: .black, design: .rounded))
      Text(detail).foregroundStyle(p.sub).font(.caption)
    }.card(p)
  }
}

struct Meter: View {
  let ratio: Double, p: Palette
  var body: some View {
    GeometryReader { geo in
      RoundedRectangle(cornerRadius: 2).fill(p.input).overlay(alignment: .leading) {
        Rectangle().fill(p.highlight).frame(width: geo.size.width * ratio)
      }.clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(p.line, lineWidth: 1.5))
    }.frame(height: 9)
  }
}

private struct SpeedMarks: View {
  let p: Palette
  var body: some View {
    Canvas { ctx, size in
      let n = p.id == .softVinyl ? 1 : 2
      for index in -n...n {
        let y = Double(index)
        var path = Path()
        path.move(to: .init(x: 0, y: size.height / 2 + y * 10 - 1.5))
        path.addLine(
          to: .init(
            x: size.width * (p.id == .softVinyl ? 0.57 : 1) - abs(y) * 13,
            y: size.height / 2 + y * 5))
        path.addLine(to: .init(x: 0, y: size.height / 2 + y * 10 + 1.5))
        path.closeSubpath()
        ctx.fill(
          path,
          with: .color(
            p.id == .coloredPencil ? p.stamp : p.id == .softVinyl ? p.ink : p.line.opacity(0.6)))
      }
    }.allowsHitTesting(false)
  }
}
