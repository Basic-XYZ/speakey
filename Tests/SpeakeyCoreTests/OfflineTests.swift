import Foundation
import Testing

@testable import SpeakeyCore

private struct Provider: ASRProvider {
  let body: @Sendable (AudioStream) async throws -> String
  func transcribe(_ audio: AudioStream) async throws -> String { try await body(audio) }
}
private func input(_ bytes: Data) -> AudioStream {
  AudioStream {
    $0.yield(bytes)
    $0.finish()
  }
}
private let echo = Provider { stream in
  var output = Data()
  for try await chunk in stream { output.append(chunk) }
  return output.base64EncodedString()
}
@Test func replayIncludesCloudPrefixAndFutureTail() async throws {
  let (stream, send) = AudioStream.makeStream()
  let prefix = Data([1, 2, 3, 4])
  let tail = Data([5, 6, 7, 8])
  send.yield(prefix)
  let cloud = Provider { audio in
    var it = audio.makeAsyncIterator()
    #expect(try await it.next() == prefix)
    throw URLError(.networkConnectionLost)
  }
  let router = ASRRouter(cloud, automatic: true, local: echo) {
    send.yield(tail)
    send.finish()
  }
  #expect(try await router.transcribe(stream) == (prefix + tail).base64EncodedString())
}
@Test func replayOnConnectAndTimeout() async throws {
  for reason in [
    URLError.Code.timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
  ] {
    let cloud = Provider { _ in throw URLError(reason) }
    let router = ASRRouter(cloud, automatic: true, local: echo)
    #expect(try await router.transcribe(input(Data([7, 8]))) == "Bwg=")
  }
}
@Test func replayBoundAndIsolation() async throws {
  let cloud = Provider { _ in throw URLError(.timedOut) }
  let count = Provider { stream in
    var n = 0
    for try await data in stream { n += data.count }
    return String(n)
  }
  let router = ASRRouter(cloud, automatic: true, local: count)
  #expect(try await router.transcribe(input(Data(repeating: 1, count: 3_000_000))) == "2880000")
  #expect(try await router.transcribe(input(Data([1, 2]))) == "2")
}
@Test func doNotFallbackForAuthOrCancel() async {
  for reason in [URLError.Code.cancelled, .userAuthenticationRequired, .badServerResponse] {
    let router = ASRRouter(Provider { _ in throw URLError(reason) }, automatic: true, local: echo)
    await #expect(throws: URLError.self) { try await router.transcribe(input(Data([1, 2]))) }
  }
}
private let fixture = ModelFile(
  name: "model.int8.onnx", size: 3,
  digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
private func root() -> URL {
  FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
}
private let fetch: OfflineModelManager.Fetch = { _, target, tick in
  try Data("abc".utf8).write(to: target)
  tick(3)
}
@Test func modelLifecycleAndSwap() async throws {
  let folder = root()
  defer { try? FileManager.default.removeItem(at: folder) }
  let manager = OfflineModelManager(root: folder, files: [fixture], fetch: fetch)
  #expect(await manager.state == .absent)
  try await manager.download()
  let installed = try #require(await manager.installed)
  #expect(await manager.state == .ready(installed))
  try await manager.download()
  let reopened = OfflineModelManager(root: folder, files: [fixture], fetch: fetch)
  try await reopened.restore()
  #expect(await reopened.installed == installed)
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["SenseVoice"])
  try await reopened.remove()
  #expect(await reopened.state == .absent)
  #expect(!FileManager.default.fileExists(atPath: installed.directory.path))
}
@Test func corruptReplacementPreservesOldModel() async throws {
  let folder = root()
  defer { try? FileManager.default.removeItem(at: folder) }
  let initial = OfflineModelManager(root: folder, files: [fixture], fetch: fetch)
  try await initial.download()
  let bad = OfflineModelManager(
    root: folder, files: [fixture], fetch: { _, url, _ in try Data("bad".utf8).write(to: url) })
  try await bad.restore()
  await #expect(throws: ModelError.checksum) { try await bad.download() }
  let meta = try #require(await bad.installed)
  #expect(try Data(contentsOf: meta.directory.appending(path: fixture.name)) == Data("abc".utf8))
  if case .failed = await bad.state {} else { Issue.record("expected failed verification") }
}
@Test func diskAndSourceGuards() async throws {
  let folder = root()
  defer { try? FileManager.default.removeItem(at: folder) }
  let manager = OfflineModelManager(
    root: folder, files: [fixture], fetch: { _, _, _ in Issue.record("unexpected download") },
    space: { _ in 0 })
  await #expect(throws: ModelError.space) { try await manager.download() }
  await #expect(throws: ModelError.source) {
    try await manager.download(from: "http://example.org")
  }
}
@Test func cancellationAndProgress() async throws {
  let folder = root()
  defer { try? FileManager.default.removeItem(at: folder) }
  let manager = OfflineModelManager(
    root: folder, files: [fixture],
    fetch: { _, _, report in
      report(1)
      try await Task.sleep(for: .seconds(5))
    })
  let job = Task { try await manager.download() }
  for _ in 0..<100 {
    if await manager.state == .downloading(1.0 / 3) { break }
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(await manager.state == .downloading(1.0 / 3))
  await #expect(throws: ModelError.busy) { try await manager.remove() }
  await manager.cancel()
  await #expect(throws: CancellationError.self) { try await job.value }
  #expect(await manager.state == .absent)
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
}
@Test func appleFallbackContract() async throws {
  let local = LocalOfflineASRProvider(
    model: nil, adapter: nil, notify: { mode in #expect(mode == .apple) },
    apple: { bytes in
      #expect(bytes == Data([1, 2]))
      return "ok"
    })
  #expect(try await local.transcribe(input(Data([1, 2]))) == "ok")
}
@Test func externalAdapterContract() async throws {
  let folder = root()
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  for name in ["model.int8.onnx", "tokens.txt"] {
    try Data("fixture".utf8).write(to: folder.appending(path: name))
  }
  let script = folder.appending(path: "adapter")
  try Data("#!/bin/sh\ntest -r \"$1/tokens.txt\" && /usr/bin/wc -c\n".utf8).write(to: script)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
  let local = LocalOfflineASRProvider(
    model: ModelMeta(directory: folder, bytes: 14), adapter: script,
    notify: { mode in #expect(mode == .senseVoice) },
    apple: { _ in
      Issue.record("unexpected fallback")
      return ""
    })
  #expect(try await local.transcribe(input(Data(repeating: 3, count: 32000))) == "32000")
}
@Test func tactileHeadersAndLengths() {
  for (cue, ms) in [(TactileCue.wake, 25), (.injected, 45), (.offlineOrError, 35)] {
    let wave = cue.wave()
    #expect(wave.prefix(4) == Data("RIFF".utf8))
    #expect(wave[8..<12] == Data("WAVE".utf8))
    #expect(wave.count == 44 + ms * 96)
    #expect(wave.suffix(2) == Data([0, 0]))
    #expect(wave.dropFirst(44).contains(where: { $0 != 0 }))
  }
}

@Test func brokenAdapterReplaysToApple() async throws {
  let folder = root()
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  for name in ["model.int8.onnx", "tokens.txt"] {
    try Data("fixture".utf8).write(to: folder.appending(path: name))
  }
  let bytes = Data(repeating: 7, count: ASRRouter.byteLimit)
  let local = LocalOfflineASRProvider(
    model: ModelMeta(directory: folder, bytes: 14), adapter: URL(fileURLWithPath: "/usr/bin/false"),
    apple: { pcm in
      #expect(pcm == bytes)
      return "recovered"
    })
  #expect(local.preferred == .senseVoice)
  #expect(try await local.transcribe(input(bytes)) == "recovered")
}

@Test func restoredModelCannotKeepStaleVerification() async throws {
  let folder = root()
  defer { try? FileManager.default.removeItem(at: folder) }
  let manager = OfflineModelManager(root: folder, files: [fixture], fetch: fetch)
  try await manager.download()
  let meta = try #require(await manager.installed)
  try Data("bad".utf8).write(to: meta.directory.appending(path: fixture.name))
  await #expect(throws: ModelError.checksum) { try await manager.restore() }
  #expect(await manager.installed == nil)
  try FileManager.default.removeItem(at: meta.directory)
  try await manager.restore()
  #expect(await manager.state == .absent)
}
