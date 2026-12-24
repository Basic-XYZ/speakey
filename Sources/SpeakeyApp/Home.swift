import SpeakeyCore
import SwiftUI

struct Home: View {
  let s: Session
  var p: Palette { s.palette }
  var body: some View {
    let example = s.history.isEmpty
    let stats = Statistics(s.history)
    let days = example ? [540, 940, 760, 1610, 990, 1260, 1842] : stats.daily
    let speed = example ? 132 : stats.wpm
    let familiarity = min(100, s.terms.filter { !$0.pending }.count * 2)
    ViewThatFits {
      HStack { status }
      VStack(alignment: .leading) { status }
    }
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Label("实时试说", systemImage: "waveform").font(.headline)
        Spacer()
        Button("离线预览") { s.simulate(offline: true) }.foregroundStyle(p.sub).disabled(!s.idle)
        Button("模拟试说") { s.simulate() }.chip(p).disabled(!s.idle)
        Button {
          if s.idle { s.begin(inject: false) } else { s.stop() }
        } label: {
          Label(s.idle ? "麦克风试说" : "结束试说", systemImage: s.idle ? "mic.fill" : "stop.fill").chip(
            p, true)
        }.disabled(s.demo || (!s.idle && s.phase != .listening && s.phase != .wake))
          .padding(.trailing, 10)
      }
      HStack(spacing: 22) {
        Text(s.scope.rawValue).font(.system(.caption, design: .monospaced).bold()).foregroundStyle(
          p.accent)
        AcousticMatrixView(
          bus: s.capture.bus, phase: s.phase ?? .listening, demo: s.preview, color: p.accent
        ).frame(width: 202)
        Text(s.phase?.rawValue ?? "预览").foregroundStyle(p.sub)
      }.frame(maxWidth: .infinity).padding(12).background(
        p.base, in: RoundedRectangle(cornerRadius: 13))
      Group {
        HStack {
          Text("原话").foregroundStyle(p.sub)
          Text(s.sample.raw).foregroundStyle(p.sub)
        }
        HStack {
          Text("纠偏").foregroundStyle(p.accent)
          Text(s.sample.result).fontWeight(.semibold)
        }
      }.lineLimit(2)
    }.card(p)
    HStack {
      Text("输入效率").font(.headline)
      Spacer()
      Text(example ? "示例数据" : "本次会话").font(.caption).foregroundStyle(p.sub)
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
              RoundedRectangle(cornerRadius: 4).fill(p.accent.opacity(i == 6 ? 1 : 0.38)).frame(
                height: max(2, 68 * Double(days[i]) / Double(max(1, days.max()!)))
              ).help("\(days[i]) 字")
              Text(
                i == 6
                  ? "今天"
                  : Calendar.current.date(byAdding: .day, value: i - 6, to: Date())!.formatted(
                    .dateTime.day())
              ).font(.caption2).foregroundStyle(p.sub)
            }
          }
        }.frame(height: 92, alignment: .bottom)
      }.card(p)
      VStack(alignment: .leading, spacing: 12) {
        Text("个人化熟悉度").font(.headline)
        Text("\(example && s.terms.isEmpty ? 68:familiarity)%").font(
          .system(size: 26, weight: .semibold, design: .rounded))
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
    Label("上下文 · 会话内存", systemImage: "memorychip").chip(p)
  }
  func metric(_ name: String, _ value: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(name).foregroundStyle(p.sub)
      Text(value).font(.system(size: 25, weight: .semibold, design: .rounded))
      Text(detail).foregroundStyle(p.sub).font(.caption)
    }.card(p)
  }
}

struct Meter: View {
  let ratio: Double, p: Palette
  var body: some View {
    GeometryReader { geo in
      Capsule().fill(p.line).overlay(alignment: .leading) {
        Capsule().fill(p.accent).frame(width: geo.size.width * ratio)
      }
    }.frame(height: 5)
  }
}
