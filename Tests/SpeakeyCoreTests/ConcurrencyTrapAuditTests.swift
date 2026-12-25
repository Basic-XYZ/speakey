import Foundation
import Testing

@testable import SpeakeyCore

/// Guard against Swift 6 SE-0423 dynamic `@MainActor` isolation traps:
/// Passing a non-`@Sendable` closure (such as `DispatchSource.setEventHandler`) from inside an
/// `@MainActor` / `NSWindow` / `NSPanel` / `NSView` type causes the Swift 6 compiler to inject a
/// hidden `_swift_task_checkIsolatedSwift(MainActor)` trap that crashes (`SIGTRAP`) when invoked
/// on a background GCD queue.
///
/// Fix rule: Use structured Swift `Task` timers on `@MainActor`, or move background GCD work into
/// a top-level `nonisolated` type outside any `@MainActor` / AppKit class.
@Test func noNonSendableDispatchSourceTimersOrAdHocAssumeIsolatedInUI() throws {
  let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
  let sourcesRoot = repoRoot.appending(path: "Sources")
  let enumerator = try #require(
    FileManager.default.enumerator(
      at: sourcesRoot, includingPropertiesForKeys: [.isRegularFileKey]))

  var swiftFiles: [URL] = []
  for case let url as URL in enumerator where url.pathExtension == "swift" {
    swiftFiles.append(url)
  }
  #expect(!swiftFiles.isEmpty)

  for file in swiftFiles {
    let content = try String(contentsOf: file, encoding: .utf8)
    let name = file.lastPathComponent
    #expect(
      !content.contains("setEventHandler"),
      "Forbidden `DispatchSource.setEventHandler` in \(name): non-@Sendable SDK closure triggers Swift 6 SE-0423 SIGTRAP when formed inside @MainActor/AppKit types. Use Swift Concurrency `Task.sleep` or a standalone nonisolated worker."
    )
    if name != "HotkeyMonitor.swift" {
      #expect(
        !content.contains("MainActor.assumeIsolated"),
        "Forbidden `MainActor.assumeIsolated` in \(name): route callbacks via `Task { @MainActor in ... }` instead of asserting queue identity at runtime."
      )
    }
  }
}
