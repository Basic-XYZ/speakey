import CryptoKit
import Foundation
import Testing

@testable import SpeakeyCore

private final class MockUpdateProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var handlers = [String: (URLRequest) -> (Int, Data)]()

  static func register(host: String, handler: @escaping (URLRequest) -> (Int, Data)) {
    lock.lock()
    handlers[host] = handler
    lock.unlock()
  }

  static func unregister(host: String) {
    lock.lock()
    handlers.removeValue(forKey: host)
    lock.unlock()
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    Self.lock.lock()
    let handler = Self.handlers[host]
    Self.lock.unlock()
    guard let handler else {
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    let (status, data) = handler(request)
    let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Length": "\(data.count)"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private struct StubDMGVerifier: DMGVerifier {
  let shouldFail: Bool
  func verifyMountedApp(dmgURL: URL, expectedBundleID: String) async throws {
    if shouldFail { throw UpdateError.invalidBundle("mock failure") }
  }
}

@Test func semanticVersionParsingAndOrdering() {
  #expect(SemanticVersion("v0.3.0") == SemanticVersion(major: 0, minor: 3, patch: 0))
  #expect(SemanticVersion("0.3") == SemanticVersion(major: 0, minor: 3, patch: 0))
  #expect(SemanticVersion("0.3.0")! < SemanticVersion("0.3.1")!)
  #expect(SemanticVersion("0.3.9")! < SemanticVersion("0.3.10")!)
  #expect(SemanticVersion("0.9.9")! < SemanticVersion("1.0.0")!)
  #expect(SemanticVersion("1.0.0-beta.1")! < SemanticVersion("1.0.0")!)
  #expect(SemanticVersion("") == nil)
  #expect(SemanticVersion("abc") == nil)
  #expect(SemanticVersion("1.2.3-") == nil)
}

@Test func updateRepositoryNormalizationAndGuards() {
  #expect(UpdateRepository.normalized("alice/Speakey") == "alice/Speakey")
  #expect(UpdateRepository.normalized("https://github.com/alice/Speakey.git") == "alice/Speakey")
  #expect(UpdateRepository.normalized("https://github.com/alice/Speakey/") == "alice/Speakey")
  #expect(UpdateRepository.normalized("../evil/repo") == nil)
  #expect(UpdateRepository.normalized("alice/bad repo") == nil)
  #expect(UpdateRepository.normalized("alice") == nil)
  #expect(UpdateRepository.normalized("http://github.com/alice/Speakey") == nil)
}

@Test func releaseParserExtractsDigestAndRejectsInsecureURLs() throws {
  let hash = String(repeating: "a", count: 64)
  let json = """
    {
      "tag_name": "v0.4.0",
      "name": "Speakey 0.4.0",
      "body": "新增原生极简主题与自动更新",
      "html_url": "https://github.com/alice/Speakey/releases/tag/v0.4.0",
      "published_at": "2026-12-25T10:00:00Z",
      "assets": [
        {
          "name": "Speakey-macOS-arm64.dmg",
          "browser_download_url": "https://github.com/alice/Speakey/releases/download/v0.4.0/Speakey-macOS-arm64.dmg",
          "size": 12345,
          "digest": "sha256:\(hash)"
        }
      ]
    }
    """
  let manifest = try ReleaseParser.parseGitHubRelease(Data(json.utf8))
  #expect(manifest.version == SemanticVersion("0.4.0"))
  #expect(manifest.sha256 == hash)
  #expect(manifest.canAutoDownload)

  let insecure = json.replacingOccurrences(of: "https://github.com/alice/Speakey/releases/download", with: "http://evil.example/download")
  #expect(throws: UpdateError.insecureDownloadURL) {
    _ = try ReleaseParser.parseGitHubRelease(Data(insecure.utf8))
  }

  let noteHash = String(repeating: "b", count: 64)
  let fromBody = """
    {
      "tag_name": "v0.4.1",
      "body": "SHA-256: \(noteHash)  Speakey-macOS-arm64.dmg",
      "html_url": "https://github.com/alice/Speakey/releases/tag/v0.4.1",
      "assets": [
        {
          "name": "Speakey-macOS-arm64.dmg",
          "browser_download_url": "https://github.com/alice/Speakey/releases/download/v0.4.1/Speakey-macOS-arm64.dmg"
        }
      ]
    }
    """
  let parsedBody = try ReleaseParser.parseGitHubRelease(Data(fromBody.utf8))
  #expect(parsedBody.sha256 == noteHash)
}

@Test func updatePreferencesDefaultsAndRoundTrip() throws {
  let legacy = Data("{\"themeID\":\"inkManga\"}".utf8)
  let decoded = try JSONDecoder().decode(Preferences.self, from: legacy)
  #expect(decoded.effectiveAutoUpdate == true)
  #expect(decoded.skippedVersion == nil)
  #expect(decoded.updateRepo == nil)

  var prefs = Preferences()
  prefs.autoUpdateEnabled = false
  prefs.skippedVersion = "0.4.0"
  prefs.updateRepo = "alice/Speakey"
  let roundTrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
  #expect(roundTrip.effectiveAutoUpdate == false)
  #expect(roundTrip.skippedVersion == "0.4.0")
  #expect(roundTrip.updateRepo == "alice/Speakey")
}

@Test func updateServiceDownloadsVerifiesAndFailsClosedOnTamper() async throws {
  let host = "updates-\(UUID().uuidString.lowercased()).test"
  let dmgPayload = Data("synthetic-dmg-payload-\(UUID().uuidString)".utf8)
  let validHash = SHA256.hash(data: dmgPayload).map { String(format: "%02x", $0) }.joined()
  let wrongHash = String(repeating: "0", count: 64)

  MockUpdateProtocol.register(host: host) { req in
    if req.url?.path.hasSuffix(".sha256") == true {
      return (200, Data("\(validHash)  Speakey-macOS-arm64.dmg\n".utf8))
    }
    return (200, dmgPayload)
  }
  defer { MockUpdateProtocol.unregister(host: host) }

  let config = URLSessionConfiguration.ephemeral
  config.protocolClasses = [MockUpdateProtocol.self]
  let session = URLSession(configuration: config)

  let root = FileManager.default.temporaryDirectory.appending(path: "speakey-upd-test-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }

  let service = UpdateService(session: session, cacheRoot: root, verifier: StubDMGVerifier(shouldFail: false))
  let goodManifest = ReleaseManifest(
    tagName: "v0.4.0",
    version: SemanticVersion("0.4.0")!,
    title: "v0.4.0",
    notes: "release",
    htmlURL: URL(string: "https://\(host)/release")!,
    publishedAt: nil,
    dmgName: "Speakey-macOS-arm64.dmg",
    dmgURL: URL(string: "https://\(host)/Speakey-macOS-arm64.dmg")!,
    dmgSize: Int64(dmgPayload.count),
    sha256: nil,
    checksumAssetURL: URL(string: "https://\(host)/Speakey-macOS-arm64.dmg.sha256")!
  )
  let staged = try await service.downloadAndVerify(manifest: goodManifest) { _ in }
  #expect(FileManager.default.fileExists(atPath: staged.path))
  #expect(try Data(contentsOf: staged) == dmgPayload)

  let tamperedManifest = ReleaseManifest(
    tagName: "v0.4.1",
    version: SemanticVersion("0.4.1")!,
    title: "v0.4.1",
    notes: "",
    htmlURL: URL(string: "https://\(host)/release")!,
    publishedAt: nil,
    dmgName: "Speakey-macOS-arm64.dmg",
    dmgURL: URL(string: "https://\(host)/Speakey-macOS-arm64.dmg")!,
    dmgSize: Int64(dmgPayload.count),
    sha256: wrongHash,
    checksumAssetURL: nil
  )
  await #expect(throws: UpdateError.checksumMismatch) {
    _ = try await service.downloadAndVerify(manifest: tamperedManifest) { _ in }
  }
  let badDir = root.appending(path: "0.4.1")
  let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: badDir.path)) ?? []
  #expect(leftovers.isEmpty)

  // Symlinked cache root must fail closed.
  let realTarget = root.appending(path: "real-target")
  try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
  let linkRoot = root.appending(path: "linked-cache")
  try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: realTarget)
  let linkedService = UpdateService(session: session, cacheRoot: linkRoot, verifier: StubDMGVerifier(shouldFail: false))
  await #expect(throws: UpdateError.symlinkDetected) {
    _ = try await linkedService.downloadAndVerify(manifest: goodManifest) { _ in }
  }
}
