import SpeakeyCore
import SwiftUI

struct MainConsoleView: View {
  @Bindable var s: Session
  var p: Palette { s.palette }
  let pages = ["首屏概览", "语音记录", "词库与记忆", "引擎与模型", "外观主题"]
  let symbols = ["square.grid.2x2", "clock.arrow.circlepath", "books.vertical", "cpu", "paintpalette"]
  var body: some View {
    HStack(spacing: 0) {
      sidebar
      Rectangle().fill(p.line).frame(width: p.isMinimal ? 1 : 2).ignoresSafeArea()
      VStack(spacing: 16) {
        HStack {
          Text(pages[s.page]).font(.system(size: p.isMinimal ? 24 : 27, weight: p.isMinimal ? .bold : .black))
          InkStamp(title: ["SPEAK!", "LOGS", "LEXICON", "ENGINES", "THEMES"][s.page], p: p).padding(
            .leading, 5)
          Spacer()
        }
        GeometryReader { geo in
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              switch s.page {
              case 0: Home(s: s)
              case 1: History(s: s)
              case 2: Lexicon(s: s, wide: geo.size.width >= 560)
              case 3: Engines(s: s)
              default: ThemeGalleryPage(s: s)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2).padding(
              .horizontal, 2
            ).padding(.trailing, 5).padding(.bottom, 20)
          }.scrollIndicators(.hidden)
        }
      }.padding(.horizontal, 26).padding(.top, 34)
        .overlay(alignment: .top) {
          ZStack {
            if !s.notice.isEmpty {
              FloatingToast(message: s.notice, p: p) { s.notice = "" }.id(s.toast.revision)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
          }.padding(.leading, 190).padding(.trailing, 24)
            .allowsHitTesting(!s.notice.isEmpty)
            .animation(.spring(duration: 0.32, bounce: 0.16), value: s.toast.revision)
        }
    }.frame(minWidth: 760, minHeight: 650).background {
      ThemePaper(p: p).ignoresSafeArea()
    }
    .foregroundStyle(p.ink).buttonStyle(
      .plain
    ).focusEffectDisabled().toggleStyle(SpeakeySwitch(p: p)).tint(
      p.id == .coloredPencil ? p.ink : p.accent
    ).preferredColorScheme(
      s.prefs.lightAppearance ? .light : .dark
    )
    .onAppear { if NSApp.activationPolicy() != .prohibited { s.monitor.refresh() } }
    .onChange(of: p.id, initial: true) { _, id in
      NSApplication.shared.applicationIconImage = ThemeImages.icon(id)
    }
  }
  var sidebar: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 10) {
        if p.isMinimal {
          SpeakeyBrandMark(id: p.id, size: 40)
        } else {
          SpeakeyBrandMark(id: p.id).frame(width: 42, height: 42).inkPanel(
            p, fill: p.id == .inkManga ? .black : p.card, radius: 11, width: 2, offset: 3
          ).rotationEffect(.degrees(-3))
        }
        VStack(alignment: .leading, spacing: 1) {
          if p.isMinimal {
            Text("Speakey").font(.system(size: 19, weight: .bold))
          } else {
            Text("Speakey").font(.system(size: 21, weight: .black, design: .rounded)).italic()
          }
          Text("快语").foregroundStyle(p.sub).font(.caption)
        }
      }.padding(.bottom, 22)
      ForEach(pages.indices, id: \.self) { i in
        Button {
          s.page = i
          s.notice = ""
        } label: {
          HStack(spacing: 8) {
            Image(systemName: symbols[i]).frame(width: 20)
            Text(pages[i]).lineLimit(1).fixedSize()
            Spacer(minLength: 1)
            if i == s.page && !p.isMinimal { Text("★").font(.system(size: 14, weight: .heavy)) }
          }.font(.system(size: 14, weight: i == s.page ? (p.isMinimal ? .semibold : .bold) : .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, p.isMinimal ? 10 : 12)
            .foregroundStyle(
              i == s.page ? p.accentInk : p.sub
            ).inkPanel(
              p, fill: i == s.page ? p.accent : Color.clear,
              radius: p.isMinimal ? 8 : 9,
              width: i == s.page ? (p.isMinimal ? 0 : 2) : 0,
              offset: i == s.page ? (p.isMinimal ? 0 : 3) : 0
            )
            .contentShape(Rectangle())
        }.focusEffectDisabled().accessibilityAddTraits(i == s.page ? .isSelected : [])
      }
      Spacer()
      if p.id.supportsAppearanceToggle {
        let darkLabel = p.isMinimal ? "深色" : "暗墨"
        let lightLabel = p.isMinimal ? "浅色" : "白纸"
        HStack(spacing: 4) {
          ForEach([false, true], id: \.self) { light in
            Button {
              s.prefs.light = light
            } label: {
              Label(light ? lightLabel : darkLabel, systemImage: light ? "sun.max" : "moon").font(
                .caption.weight(p.isMinimal ? .semibold : .bold)
              )
              .foregroundStyle(s.prefs.light == light ? p.accentInk : p.sub).frame(
                maxWidth: .infinity
              )
              .padding(.vertical, 7).background(
                s.prefs.light == light ? p.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: p.isMinimal ? 7 : 8)
              )
              .contentShape(Rectangle())
            }.focusEffectDisabled().accessibilityAddTraits(
              s.prefs.light == light ? .isSelected : [])
          }
        }.padding(4).inkPanel(p, fill: p.card, radius: 10, width: p.isMinimal ? 1 : 1.8, offset: p.isMinimal ? 0 : 2)
      }
      VStack(alignment: .leading, spacing: 10) {
        Label(s.hotkeyStatus.rawValue, systemImage: "keyboard").font(.caption)
          .foregroundStyle(p.sub)
        HotkeyPicker(s: s).tint(p.ink)
        switch s.hotkeyStatus {
        case .accessibility, .input, .unavailable:
          let input = s.hotkeyStatus != .accessibility
          Button(input ? "打开输入监控设置 ↗" : "打开辅助功能设置 ↗") {
            if input {
              _ = CGRequestListenEventAccess()
            } else {
              _ = HotkeyMonitor.requestAccessibilityPrompt()
            }
            s.notice = "若已勾选仍无效，请选中 Speakey 点左下角「-」移除后再点「+」重新添加"
            let pane = input ? "Privacy_ListenEvent" : "Privacy_Accessibility"
            NSWorkspace.shared.open(
              URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane)!)
          }.font(.caption).foregroundStyle(p.ink)
          if s.hotkeyStatus == .unavailable {
            Button("重连全局热键 ↻") {
              s.install()
              if !s.global { s.notice = "未连接，请检查输入监控和辅助功能授权后退出并重新启动 Speakey" }
            }.font(.caption)
          }
        case .secure: Text("请退出密码输入框").font(.caption)
        case .listening, .verified: EmptyView()
        }
      }.card(p)
    }.padding(17).padding(.top, 22).frame(width: 198).background(p.side)
  }
}
struct HotkeyPicker: View {
  let s: Session
  @State var recording = false
  var body: some View {
    let mode = s.prefs.effectiveTriggerMode
    Menu((mode == .toggle ? "点按  " : "按住  ") + s.prefs.keyName) {
      ForEach(TriggerMode.allCases, id: \.self) { item in
        Button((item == mode ? "✓ " : "") + item.rawValue + (item == .toggle ? "（按一下说，再按结束）" : "")) {
          s.prefs.triggerMode = item
          s.install()
        }
      }
      Divider()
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
