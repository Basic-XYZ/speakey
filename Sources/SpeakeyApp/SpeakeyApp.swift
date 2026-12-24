import SpeakeyCore
import SwiftUI

@main struct SpeakeyApp: App {
  @State var session = Session()
  @Environment(\.openWindow) var openWindow
  var body: some Scene {
    Window("快语 Speakey", id: "console") {
      MainConsoleView(s: session).onAppear { session.install() }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in if session.idle { session.install() } }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
        ) { _ in session.ducker.restore() }
    }.defaultSize(width: 1100, height: 790).windowStyle(.hiddenTitleBar)
    MenuBarExtra("Speakey", systemImage: "waveform") {
      Button("打开快语 Speakey") {
        openWindow(id: "console")
        NSApp.activate(ignoringOtherApps: true)
      }
      Button("模拟试说") { session.simulate() }.disabled(!session.idle)
      Button("退出 Speakey") {
        session.ducker.restore()
        NSApp.terminate(nil)
      }.keyboardShortcut("q")
    }
  }
}
