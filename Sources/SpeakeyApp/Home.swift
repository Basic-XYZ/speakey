import SpeakeyCore
import SwiftUI

struct Home: View {
  let s: Session
  var p: Palette { s.palette }
  var stats: VoiceProgression { s.progression }
  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) { status }.padding(.vertical, 2)
    }
    UpdateBanner(s: s)
    if let firstPending = s.pendingAudioRecords.first {
      HStack(spacing: 10) {
        Image(systemName: "waveform.badge.exclamationmark").font(.headline)
        VStack(alignment: .leading, spacing: 2) {
          Text("有 \(s.pendingAudioRecords.count) 段已保全录音待转写").font(.subheadline.bold())
          Text("断网或异常退出未丢字，联网后一键找回并复制到剪贴板").font(.caption).foregroundStyle(p.sub)
        }
        Spacer()
        Button(s.retranscribing.contains(firstPending.id) ? "转写中…" : "一键转写") {
          s.retryTranscribe(firstPending)
        }.chip(p, true).disabled(s.retranscribing.contains(firstPending.id))
        Button("查看") { s.page = 1 }.chip(p)
      }.card(p)
    }
    hero
      .task {
        if let last = stats.last7Days.last, !Calendar.current.isDateInToday(last.date) {
          await s.refreshProgression()
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
        Task { await s.refreshProgression() }
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
        Task { await s.refreshProgression() }
      }
    HStack(spacing: 12) {
      metric(
        "今日字数", stats.todayChars.formatted() + " 字",
        stats.todaySeconds > 0 ? String(format: "打字速度的 %.1f 倍", stats.speedRatio) : "开口后对比语速")
      metric("累计省时", stats.savedMinutes.formatted() + " 分钟", "按每分钟打字 200 字")
      Button {
        s.page = 2
      } label: {
        metric("个人词库", "\(s.terms.filter { !$0.pending }.count) 条", "累计纠偏 \(stats.corrections) 次")
      }.buttonStyle(.plain)
    }
    trial
  }
  @ViewBuilder var status: some View {
    Button {
      s.page = 3
    } label: {
      Label(s.prefs.service.rawValue, systemImage: "waveform")
    }.chip(p)
    let model = s.prefs.models.first { $0.id == s.prefs.main }?.model
    Button {
      s.page = 3
    } label: {
      Label(s.prefs.polishing ? model ?? s.prefs.main : "润色已关闭", systemImage: "sparkles")
    }.chip(p)
    Button {
      s.monitor.refresh()
      let mode = s.prefs.effectiveTriggerMode.rawValue
      s.notice = "\(s.prefs.keyName) · \(mode) · \(s.hotkeyStatus.rawValue)"
    } label: {
      Label(s.prefs.keyName + (s.global ? " · 全局监听中" : " · 全局暂停"), systemImage: "keyboard")
    }.chip(p)
  }
  var checkIn: String {
    if stats.checkedInToday { return "✓ 今日已打卡 · 连续 \(stats.streakDays) 天" }
    if stats.streakPendingToday { return "连续 \(stats.streakDays) 天 · 今天说一句续上连胜！" }
    let action = s.prefs.effectiveTriggerMode == .toggle ? "按一下 " : "按住 "
    return "待开麦 · " + action + s.prefs.keyName + " 打卡今日第一句"
  }
  var goal: String {
    if let next = stats.next {
      return "距 Lv.\(stats.level + 1) " + next.title + " 还差 " + stats.remaining.formatted() + " 字"
    }
    return "已满级 · 超越千万里程碑 " + (stats.totalChars - stats.rank.minimum).formatted() + " 字"
  }
  var hero: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        if p.isMinimal {
          HStack(spacing: 8) {
            Text("LV.\(stats.level)").font(.system(size: 12, weight: .bold).monospacedDigit())
              .foregroundStyle(p.accentInk)
              .padding(.horizontal, 8).padding(.vertical, 4)
              .background(p.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(stats.rank.title).font(.system(size: 19, weight: .bold))
          }
        } else {
          Text("LV.\(stats.level)  " + stats.rank.title).font(
            .system(size: 21, weight: .black, design: .rounded)
          ).italic()
            .foregroundStyle(p.stampInk).padding(.horizontal, 12).padding(.vertical, 6)
            .inkPanel(p, fill: p.stamp, radius: 4, width: 2, offset: 3).rotationEffect(.degrees(-2))
        }
        Spacer()
        Text(checkIn).chip(p, stats.checkedInToday)
      }.padding(.vertical, 3)
      HStack(alignment: .firstTextBaseline) {
        Text("累计 " + stats.totalChars.formatted() + " 字").font(.headline)
        Spacer()
        Text(goal).foregroundStyle(p.sub)
        Text("\(Int(stats.fraction * 100))%").bold().monospacedDigit()
      }
      Meter(ratio: stats.fraction, p: p, height: 16)
      HStack {
        Text("近 7 日打卡").bold()
        Spacer()
        Text(
          stats.totalChars == 0
            ? "说出第一句，点亮今天的印章" : "已开麦 \(stats.last7Days.filter(\.checkedIn).count) 天"
        )
        .foregroundStyle(p.sub)
      }.font(.caption)
      week
    }.card(p)
  }
  var week: some View {
    let peak = max(1, stats.last7Days.map(\.chars).max() ?? 0)
    return HStack(spacing: 6) {
      ForEach(stats.last7Days, id: \.date) { day in
        let today = day.date == stats.last7Days.last?.date
        VStack(spacing: 6) {
          Text(day.chars.formatted()).font(.caption.bold()).monospacedDigit().foregroundStyle(
            day.checkedIn ? p.ink : p.sub)
          ZStack(alignment: .bottom) {
            Rectangle().fill(p.line.opacity(p.isMinimal ? 1 : 0.45)).frame(height: 1)
            if day.checkedIn {
              if p.isMinimal {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                  .fill(today ? p.highlight : p.sub.opacity(0.28))
                  .frame(width: 28, height: max(5, 44 * Double(day.chars) / Double(peak)))
              } else {
                RoundedRectangle(cornerRadius: 3).fill(today ? p.highlight : p.raised)
                  .overlay { if !today { PrintDots(color: p.line.opacity(0.58), step: 4) } }
                  .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.line, lineWidth: 1.8))
                  .frame(width: 33, height: max(5, 44 * Double(day.chars) / Double(peak)))
              }
            }
          }.frame(height: 44, alignment: .bottom)
          HStack(spacing: 4) {
            if day.checkedIn {
              Image(systemName: "checkmark").font(.system(size: 10, weight: p.isMinimal ? .bold : .black))
                .foregroundStyle(p.accentInk).frame(width: 18, height: 18).background(
                  p.accent, in: Circle())
            } else {
              Circle().strokeBorder(
                p.line,
                style: p.isMinimal ? StrokeStyle(lineWidth: 1) : StrokeStyle(lineWidth: 1.5, dash: [3, 2])
              ).frame(width: 18, height: 18)
            }
            Text(
              today
                ? "今日"
                : day.date.formatted(
                  .dateTime.locale(Locale(identifier: "zh_CN")).weekday(.abbreviated))
            ).font(.caption.bold())
          }
        }.frame(maxWidth: .infinity)
      }
    }.lineLimit(1).minimumScaleFactor(0.7)
  }
  var trial: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("实时试说", systemImage: "waveform").font(.headline)
        Spacer()
        Text(s.demo ? "动画预览" : s.phase == nil ? "试说计入打卡，不写入光标" : s.isTrial ? "试说中" : "全局听写中").font(
          .caption
        ).foregroundStyle(p.sub)
        Button {
          if s.idle { s.begin(inject: false) } else { s.stop() }
        } label: {
          Label(s.isTrial ? "结束试说" : "麦克风试说", systemImage: s.isTrial ? "stop.fill" : "mic.fill")
        }.chip(p, true).disabled(!s.idle && !(s.isTrial && s.recording))
      }
      ZStack {
        if p.isMinimal {
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.raised.opacity(0.65))
        } else {
          ThemePaper(p: p, preview: true).clipShape(RoundedRectangle(cornerRadius: 9))
          HStack {
            SpeedMarks(p: p).frame(width: 52, height: 40)
            Spacer()
            SpeedMarks(p: p).frame(width: 52, height: 40).scaleEffect(x: -1)
          }.padding(.horizontal, 14)
        }
        SpeechBubble(session: s)
      }.frame(height: 96).overlay(
        RoundedRectangle(cornerRadius: p.isMinimal ? 10 : 9).strokeBorder(
          p.isMinimal ? p.line : p.line.opacity(0.7),
          style: p.isMinimal ? StrokeStyle(lineWidth: 1) : StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
      if let latest = s.latest {
        Button {
          s.page = 1
        } label: {
          Text("最近一次 · " + latest.result).lineLimit(1).foregroundStyle(p.sub)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }.card(p)
  }
  func metric(_ name: String, _ value: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(name).foregroundStyle(p.sub)
      Text(value).font(
        .system(size: 23, weight: p.isMinimal ? .bold : .black, design: p.isMinimal ? .default : .rounded))
      Text(detail).foregroundStyle(p.sub).font(.caption)
    }.lineLimit(1).minimumScaleFactor(0.68).card(p)
  }
}

struct Meter: View {
  let ratio: Double, p: Palette
  var height: CGFloat = 9
  var body: some View {
    if p.isMinimal {
      let h = min(height, 7)
      GeometryReader { geo in
        Capsule(style: .continuous).fill(p.raised).overlay(alignment: .leading) {
          Capsule(style: .continuous).fill(p.highlight).frame(width: max(0, geo.size.width * ratio))
        }
      }.frame(height: h)
    } else {
      GeometryReader { geo in
        RoundedRectangle(cornerRadius: 2).fill(p.input).overlay(alignment: .leading) {
          Rectangle().fill(p.highlight).frame(width: geo.size.width * ratio)
        }.clipShape(RoundedRectangle(cornerRadius: 2))
          .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(p.line, lineWidth: 1.5))
      }.frame(height: height)
    }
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
