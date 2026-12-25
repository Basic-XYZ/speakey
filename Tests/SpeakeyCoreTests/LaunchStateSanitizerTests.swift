import Foundation
import Testing

@testable import SpeakeyCore

@Test func launchStateSanitizerDisablesWindowRestorationAndClearsCrashMarkers() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appending(
    path: "speakey-launch-sanitizer-\(UUID().uuidString)", directoryHint: .isDirectory)
  defer { try? fm.removeItem(at: root) }

  let savedState =
    root
    .appending(path: "Saved Application State/app.speakey.mac.savedState", directoryHint: .isDirectory)
  let otherSavedState =
    root
    .appending(path: "Saved Application State/com.other.app.savedState", directoryHint: .isDirectory)
  let crashDir =
    root
    .appending(path: "Application Support/CrashReporter", directoryHint: .isDirectory)

  try fm.createDirectory(at: savedState, withIntermediateDirectories: true)
  try fm.createDirectory(at: otherSavedState, withIntermediateDirectories: true)
  try fm.createDirectory(at: crashDir, withIntermediateDirectories: true)

  try Data("window".utf8).write(to: savedState.appending(path: "windows.plist"))
  let speakeyMarker = crashDir.appending(path: "Speakey_A9318E0A-1532-5538.plist")
  let unrelatedMarker = crashDir.appending(path: "OtherApp_A9318E0A-1532-5538.plist")
  try Data("crash".utf8).write(to: speakeyMarker)
  try Data("keep".utf8).write(to: unrelatedMarker)

  let suiteName = "app.speakey.tests.launch.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suiteName))
  defer { defaults.removePersistentDomain(forName: suiteName) }

  LaunchStateSanitizer.disableWindowRestoration(
    defaults: defaults,
    bundleID: "app.speakey.mac",
    appName: "Speakey",
    libraryDirectory: root
  )

  #expect(defaults.bool(forKey: "ApplePersistenceIgnoreState") == true)
  #expect(defaults.bool(forKey: "NSQuitAlwaysKeepsWindows") == false)
  #expect(!fm.fileExists(atPath: savedState.path))
  #expect(fm.fileExists(atPath: otherSavedState.path))
  #expect(!fm.fileExists(atPath: speakeyMarker.path))
  #expect(fm.fileExists(atPath: unrelatedMarker.path))
}

@Test func launchStateSanitizerIdentifiesWedgedPreLaunchPeersOnly() {
  let now = Date(timeIntervalSince1970: 1_700_000_100)
  #expect(
    LaunchStateSanitizer.isWedgedPreLaunchPeer(
      isFinishedLaunching: false,
      launchDate: now.addingTimeInterval(-6.0),
      now: now,
      threshold: 5.0
    ) == true
  )
  #expect(
    LaunchStateSanitizer.isWedgedPreLaunchPeer(
      isFinishedLaunching: false,
      launchDate: now.addingTimeInterval(-1.5),
      now: now,
      threshold: 5.0
    ) == false
  )
  #expect(
    LaunchStateSanitizer.isWedgedPreLaunchPeer(
      isFinishedLaunching: true,
      launchDate: now.addingTimeInterval(-600.0),
      now: now,
      threshold: 5.0
    ) == false
  )
  #expect(
    LaunchStateSanitizer.isWedgedPreLaunchPeer(
      isFinishedLaunching: false,
      launchDate: nil,
      now: now,
      threshold: 5.0
    ) == false
  )
}
