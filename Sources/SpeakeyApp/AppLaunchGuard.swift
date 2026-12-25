import Darwin
import SpeakeyCore
import SwiftUI

@MainActor final class AppLaunchGuard: NSObject, NSApplicationDelegate {
  private static let reveal = Notification.Name("app.speakey.mac.reveal")
  private static var lockFD: Int32 = -1
  static var initialTheme: ThemeID = .inkManga
  static var onReady: (@MainActor () -> Void)?
  var reopen: (() -> Void)?

  static func enter() {
    let id = Bundle.main.bundleIdentifier
    LaunchStateSanitizer.disableWindowRestoration(bundleID: id)
    guard let id else { return }

    let root = URL.applicationSupportDirectory.appending(path: "Speakey")
    do {
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch { NSLog("Speakey: application support unavailable") }

    let now = Date()
    let initialPeers = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
      $0.processIdentifier != getpid() && !$0.isTerminated
    }
    var terminatedWedgedPeer = false
    for peer in initialPeers
    where LaunchStateSanitizer.isWedgedPreLaunchPeer(
      isFinishedLaunching: peer.isFinishedLaunching, launchDate: peer.launchDate, now: now)
    {
      _ = peer.forceTerminate()
      terminatedWedgedPeer = true
    }
    if terminatedWedgedPeer {
      usleep(150_000)
    }

    let fd = open(
      root.appending(path: ".instance").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    var locked = fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0
    if fd >= 0 && !locked && terminatedWedgedPeer {
      for _ in 0..<4 where !locked {
        usleep(50_000)
        locked = flock(fd, LOCK_EX | LOCK_NB) == 0
      }
    }

    let peers = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
      $0.processIdentifier != getpid() && !$0.isTerminated
        && !LaunchStateSanitizer.isWedgedPreLaunchPeer(
          isFinishedLaunching: $0.isFinishedLaunching, launchDate: $0.launchDate, now: now)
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

  static func markWindowsNonRestorable() {
    for window in NSApp.windows {
      window.isRestorable = false
      window.restorationClass = nil
    }
  }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func application(_ app: NSApplication, shouldSaveApplicationState coder: NSCoder) -> Bool {
    false
  }

  func application(_ app: NSApplication, shouldRestoreApplicationState coder: NSCoder) -> Bool {
    false
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    LaunchStateSanitizer.disableWindowRestoration(bundleID: Bundle.main.bundleIdentifier)
    if NSApp.activationPolicy() != .prohibited {
      NSApp.applicationIconImage = ThemeImages.icon(Self.initialTheme)
    }
    Self.markWindowsNonRestorable()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    Self.markWindowsNonRestorable()
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(show), name: Self.reveal, object: Bundle.main.bundleIdentifier)
    let ready = Self.onReady
    Self.onReady = nil
    ready?()
  }

  @objc private func show(_ notification: Notification) {
    revealConsole()
  }

  private func revealConsole() {
    reopen?()
    Self.markWindowsNonRestorable()
    if NSApp.activationPolicy() != .prohibited {
      NSApp.activate()
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    revealConsole()
    return reopen == nil
  }
}
