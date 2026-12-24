import Darwin
import SwiftUI

@MainActor final class AppLaunchGuard: NSObject, NSApplicationDelegate {
  private static let reveal = Notification.Name("app.speakey.mac.reveal")
  private static var lockFD: Int32 = -1
  var reopen: (() -> Void)?
  static func enter() {
    guard let id = Bundle.main.bundleIdentifier else { return }
    let root = URL.applicationSupportDirectory.appending(path: "Speakey")
    do {
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch { NSLog("Speakey: application support unavailable") }
    let fd = open(
      root.appending(path: ".instance").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    let locked = fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0
    let peers = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
      $0.processIdentifier != getpid() && !$0.isTerminated
    }
    if let owner = peers.first(where: { $0.isFinishedLaunching }) ?? (locked ? nil : peers.first) {
      DistributedNotificationCenter.default().postNotificationName(
        reveal, object: id, userInfo: nil, deliverImmediately: true)
      owner.activate(options: [.activateAllWindows])
      exit(EXIT_SUCCESS)
    }
    if fd >= 0 && !locked { exit(EXIT_SUCCESS) }
    lockFD = fd
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(show), name: Self.reveal, object: Bundle.main.bundleIdentifier)
  }
  @objc private func show(_ notification: Notification) {
    revealConsole()
  }

  private func revealConsole() {
    reopen?()
    NSApp.activate()
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    revealConsole()
    return reopen == nil
  }
}
