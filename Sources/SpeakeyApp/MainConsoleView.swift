import SpeakeyCore
import SwiftUI

extension View {
  func card(_ p: Palette) -> some View {
    padding(18).frame(maxWidth: .infinity, alignment: .leading).background(
      p.card, in: RoundedRectangle(cornerRadius: 16)
    ).overlay(RoundedRectangle(cornerRadius: 16).stroke(p.line))
  }
  func chip(_ p: Palette, _ selected: Bool = false) -> some View {
    font(.system(size: 12, weight: .medium)).foregroundStyle(selected ? p.accent : p.sub).padding(
      .horizontal, 11
    ).padding(.vertical, 7).background(p.raised, in: Capsule()).overlay(
      Capsule().stroke(selected ? p.accent.opacity(0.55) : p.line))
  }
}
struct MainConsoleView: View {
  @Bindable var s: Session
  var p: Palette { s.palette }
  let pages = ["首屏概览", "语音记录", "词库与记忆", "引擎与模型"]
  let symbols = ["square.grid.2x2", "clock.arrow.circlepath", "books.vertical", "cpu"]
  var body: some View {
    HStack(spacing: 0) {
      sidebar
      Divider()
      VStack(spacing: 16) {
        HStack {
          Text(pages[s.page]).font(.system(size: 25, weight: .bold))
          Spacer()
        }
        if !s.notice.isEmpty {
          HStack {
            Text(s.notice)
            Spacer()
            Button("关闭") { s.notice = "" }
          }.chip(p)
        }
        GeometryReader { geo in
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              switch s.page {
              case 0: Home(s: s)
              case 1: History(s: s)
              case 2: Lexicon(s: s, wide: geo.size.width >= 560)
              default: Engines(s: s)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 20)
          }.scrollIndicators(.hidden)
        }
      }.padding(.horizontal, 26).padding(.top, 34)
    }.frame(minWidth: 760, minHeight: 650).background(p.base).foregroundStyle(p.ink).buttonStyle(
      .plain
    ).tint(p.accent).preferredColorScheme(s.prefs.light ? .light : .dark)
  }
  var sidebar: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 10) {
        Image(systemName: "waveform").font(.title2.bold()).foregroundStyle(p.accent).frame(
          width: 38, height: 38
        ).background(p.raised, in: RoundedRectangle(cornerRadius: 11))
        VStack(alignment: .leading) {
          Text("Speakey").font(.title2.bold())
          Text("快语").foregroundStyle(p.sub).font(.caption)
        }
      }.padding(.bottom, 26)
      ForEach(pages.indices, id: \.self) { i in
        Button {
          s.page = i
          s.notice = ""
        } label: {
          HStack(spacing: 12) {
            Image(systemName: symbols[i]).frame(width: 20)
            Text(pages[i])
            Spacer()
            if i == s.page { Circle().fill(p.accent).frame(width: 5, height: 5) }
          }.font(.system(size: 14, weight: .medium)).padding(12).foregroundStyle(
            i == s.page ? p.ink : p.sub
          ).background(i == s.page ? p.raised : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
      }
      Spacer()
      HStack(spacing: 4) {
        ForEach([false, true], id: \.self) { light in
          Button {
            s.prefs.light = light
          } label: {
            Label(light ? "亮色" : "暗色", systemImage: light ? "sun.max" : "moon").font(
              .caption.weight(.medium)
            )
            .foregroundStyle(s.prefs.light == light ? p.accent : p.sub).frame(maxWidth: .infinity)
            .padding(.vertical, 7).background(
              s.prefs.light == light ? p.raised : Color.clear, in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
          }.accessibilityAddTraits(s.prefs.light == light ? .isSelected : [])
        }
      }.padding(4).background(p.base, in: RoundedRectangle(cornerRadius: 11))
      VStack(alignment: .leading, spacing: 10) {
        Label(s.global ? "全局热键已就绪" : "仅应用内可用", systemImage: "keyboard").font(.caption)
          .foregroundStyle(p.sub)
        HotkeyPicker(s: s)
        if !s.global {
          Button("打开辅助功能设置 ↗") {
            NSWorkspace.shared.open(
              URL(
                string:
                  "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
          }.font(.caption).foregroundStyle(p.accent)
        }
      }.card(p)
    }.padding(16).padding(.top, 22).frame(width: 198).background(p.side)
  }
}
struct HotkeyPicker: View {
  let s: Session
  @State var recording = false
  var body: some View {
    Menu("按住  " + s.prefs.keyName) {
      ForEach(HotkeyMonitor.keys.keys.sorted(), id: \.self) { key in
        Button(HotkeyMonitor.keys[key]!) {
          s.prefs.key = key
          s.prefs.flags = 0
          s.prefs.keyName = HotkeyMonitor.keys[key]!
          s.install()
        }
      }
      Button("录制组合键…") { recording = true }
    }.menuStyle(.borderlessButton).popover(isPresented: $recording) {
      Text("按住修饰键并输入字母").padding().focusable().onKeyPress { press in
        guard let event = NSApp.currentEvent else { return .ignored }
        let flags = event.modifierFlags.intersection([.option, .control, .command, .shift])
        guard !flags.isEmpty else { return .ignored }
        s.prefs.flags = flags.rawValue
        s.prefs.key = event.keyCode
        s.prefs.keyName =
          (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
          + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
          + press.characters.uppercased()
        recording = false
        s.install()
        return .handled
      }
    }
  }
}
