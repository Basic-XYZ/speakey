import Foundation
import Testing

@testable import SpeakeyCore

private var fm: FileManager { FileManager.default }

func credentialFixture(service: String = "app.speakey.tests." + UUID().uuidString) -> KeychainStore
{
  let store = KeychainStore(service: service)
  let dir = store.fileURL.deletingLastPathComponent()
  precondition(
    dir.deletingLastPathComponent().path == fm.temporaryDirectory.path
      && dir.lastPathComponent.hasPrefix("Speakey-"))
  return store
}

@Test func credentialIsolationAndModes() throws {
  let service = "../" + UUID().uuidString
  let store = credentialFixture(service: service)
  let dir = store.fileURL.deletingLastPathComponent()
  try fm.createDirectory(
    at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
  defer { try? fm.removeItem(at: dir) }
  try store.set("z", "last")
  try store.set("a", "first")
  #expect(try KeychainStore(service: service).read("a") == "first")
  let other = credentialFixture()
  defer { try? fm.removeItem(at: other.fileURL.deletingLastPathComponent()) }
  #expect(try other.read("a") == nil)
  #expect(try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
  #expect(try fm.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int == 0o600)
  #expect(try String(contentsOf: store.fileURL, encoding: .utf8) == #"{"a":"first","z":"last"}"#)
  #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["credentials.json"])
}

@Test(arguments: [true, false]) func credentialRejectsLinks(parent: Bool) throws {
  let target = credentialFixture()
  let link = credentialFixture()
  try target.set("a", "unchanged")
  let dir = link.fileURL.deletingLastPathComponent()
  defer {
    try? fm.removeItem(at: dir)
    try? fm.removeItem(at: target.fileURL.deletingLastPathComponent())
  }
  if parent {
    try fm.createSymbolicLink(
      at: dir, withDestinationURL: target.fileURL.deletingLastPathComponent())
  } else {
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: link.fileURL, withDestinationURL: target.fileURL)
  }
  #expect(throws: (any Error).self) { try link.read("a") }
  #expect(!link.configured("a"))
  #expect(throws: (any Error).self) { try link.set("a", "changed") }
  #expect(throws: (any Error).self) { try link.remove("a") }
  #expect(try target.read("a") == "unchanged")
}

@Test func corruptCredentialsStayIntact() throws {
  let store = credentialFixture()
  defer { try? fm.removeItem(at: store.fileURL.deletingLastPathComponent()) }
  try store.set("a", "fixture")
  let broken = Data("{".utf8)
  try broken.write(to: store.fileURL)
  #expect(throws: CocoaError(.fileReadCorruptFile)) { try store.read("a") }
  #expect(!store.configured("a"))
  #expect(throws: CocoaError(.fileReadCorruptFile)) { try store.set("b", "fixture") }
  #expect(try Data(contentsOf: store.fileURL) == broken)
}

@Test func concurrentCredentialWriters() async throws {
  let service = UUID().uuidString
  let store = credentialFixture(service: service)
  defer { try? fm.removeItem(at: store.fileURL.deletingLastPathComponent()) }
  try await withThrowingTaskGroup(of: Void.self) { group in
    for i in 0..<48 {
      group.addTask { try KeychainStore(service: service).set(String(i), String(i)) }
    }
    try await group.waitForAll()
  }
  for i in 0..<48 { #expect(try store.read(String(i)) == String(i)) }
}

@Test func credentialsAvoidSystemPrompts() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let source = try String(
    contentsOf: root.appending(path: "Sources/SpeakeyCore/System/KeychainStore.swift"),
    encoding: .utf8)
  for api in ["Security", "LocalAuthentication", "SecItem"] { #expect(!source.contains(api)) }
}
