import Foundation

/// Prevents macOS AppKit Persistent Window State Restoration (`NSPersistentUICrashHandler`)
/// from trapping single-window utility launches inside a pre-launch modal alert
/// ("The last time you opened Speakey, it unexpectedly quit while reopening windows..."),
/// during which AppKit rejects `Cmd+Q` / Dock Quit (`Failed responder chain validation for terminate:`).
public enum LaunchStateSanitizer {
  public static func disableWindowRestoration(
    defaults: UserDefaults = .standard,
    bundleID: String?,
    appName: String = "Speakey",
    libraryDirectory: URL = URL.libraryDirectory
  ) {
    defaults.register(defaults: [
      "NSQuitAlwaysKeepsWindows": false,
      "ApplePersistenceIgnoreState": true,
    ])
    defaults.set(false, forKey: "NSQuitAlwaysKeepsWindows")
    defaults.set(true, forKey: "ApplePersistenceIgnoreState")

    let fm = FileManager.default
    if let bundleID, !bundleID.isEmpty {
      let savedState =
        libraryDirectory
        .appending(path: "Saved Application State", directoryHint: .isDirectory)
        .appending(path: "\(bundleID).savedState", directoryHint: .isDirectory)
      removeIfNotSymlink(savedState, using: fm)
    }

    let crashReporterDir =
      libraryDirectory
      .appending(path: "Application Support", directoryHint: .isDirectory)
      .appending(path: "CrashReporter", directoryHint: .isDirectory)
    let prefix = "\(appName)_"
    if let entries = try? fm.contentsOfDirectory(
      at: crashReporterDir,
      includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
      options: [.skipsHiddenFiles]
    ) {
      for entry in entries
      where entry.lastPathComponent.hasPrefix(prefix) && entry.pathExtension == "plist" {
        guard
          let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
          values.isRegularFile == true,
          values.isSymbolicLink != true
        else { continue }
        try? fm.removeItem(at: entry)
      }
    }
  }

  /// Detects a zombie peer stuck before `applicationDidFinishLaunching` (e.g. wedged in a pre-launch
  /// modal loop) for at least `threshold` seconds so a fresh user launch can replace it cleanly.
  public static func isWedgedPreLaunchPeer(
    isFinishedLaunching: Bool,
    launchDate: Date?,
    now: Date = Date(),
    threshold: TimeInterval = 5.0
  ) -> Bool {
    guard !isFinishedLaunching, let launchDate else { return false }
    return now.timeIntervalSince(launchDate) >= threshold
  }

  private static func removeIfNotSymlink(_ url: URL, using fm: FileManager) {
    guard
      let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
      values.isSymbolicLink != true
    else { return }
    try? fm.removeItem(at: url)
  }
}
