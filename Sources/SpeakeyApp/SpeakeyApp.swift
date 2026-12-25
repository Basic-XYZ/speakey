import SpeakeyCore
import SwiftUI

@main struct SpeakeyApp: App {
  @NSApplicationDelegateAdaptor(AppLaunchGuard.self) private var delegate
  @State var session: Session
  init() {
    AppLaunchGuard.enter()
    let shared = Session()
    AppLaunchGuard.initialTheme = shared.prefs.themeID
    AppLaunchGuard.onReady = { shared.install() }
    _session = State(initialValue: shared)
  }
  @Environment(\.openWindow) var openWindow
  var body: some Scene {
    Window("快语 Speakey", id: "console") {
      MainConsoleView(s: session).onAppear {
        AppLaunchGuard.markWindowsNonRestorable()
        let open = openWindow
        delegate.reopen = {
          open(id: "console")
          AppLaunchGuard.markWindowsNonRestorable()
        }
        session.revealConsole = delegate.reopen
        if NSApp.activationPolicy() != .prohibited {
          NSApp.activate()
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in session.monitor.refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
      ) { _ in session.monitor.applicationResignedActive() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
      ) { _ in
        session.shutdownSafely()
      }
    }.defaultSize(width: 1100, height: 790).windowStyle(.hiddenTitleBar)
    MenuBarExtra {
      Button("打开快语 Speakey") {
        openWindow(id: "console")
        NSApp.activate(ignoringOtherApps: true)
      }
      Button("模拟试说") { session.simulate() }.disabled(!session.idle)
      Divider()
      Button(session.updateMenuTitle) {
        if case .readyToInstall = session.updateState {
          session.installReadyUpdate()
        } else {
          session.page = 3
          openWindow(id: "console")
          NSApp.activate(ignoringOtherApps: true)
          Task { await session.checkForUpdates(manual: true) }
        }
      }
      Divider()
      Button("退出 Speakey") {
        session.shutdownSafely()
        NSApp.terminate(nil)
      }.keyboardShortcut("q")
    } label: {
      Image(nsImage: ThemeImages.menu).renderingMode(.template).accessibilityLabel("快语 Speakey")
    }
  }
}
