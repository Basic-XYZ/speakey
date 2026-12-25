import CryptoKit
import Foundation

public struct SemanticVersion: Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
  public let major: Int
  public let minor: Int
  public let patch: Int
  public let prerelease: String?

  public init?(_ raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let stripped =
      (trimmed.hasPrefix("v") || trimmed.hasPrefix("V"))
      ? String(trimmed.dropFirst())
      : trimmed
    let buildSplit = stripped.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
    let coreAndPre = String(buildSplit[0])
    let preSplit = coreAndPre.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    let coreParts = preSplit[0].split(separator: ".", omittingEmptySubsequences: false)
    guard (2...3).contains(coreParts.count) else { return nil }
    guard let maj = Int(coreParts[0]), maj >= 0,
      let min = Int(coreParts[1]), min >= 0
    else { return nil }
    let pat: Int
    if coreParts.count == 3 {
      guard let p = Int(coreParts[2]), p >= 0 else { return nil }
      pat = p
    } else {
      pat = 0
    }
    let pre = preSplit.count == 2 ? String(preSplit[1]) : nil
    if let pre, pre.isEmpty { return nil }
    self.major = maj
    self.minor = min
    self.patch = pat
    self.prerelease = pre
  }

  public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
    self.major = major
    self.minor = minor
    self.patch = patch
    self.prerelease = prerelease
  }

  public var description: String {
    let base = "\(major).\(minor).\(patch)"
    return prerelease.map { "\(base)-\($0)" } ?? base
  }

  public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
    if lhs.major != rhs.major { return lhs.major < rhs.major }
    if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
    if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
    switch (lhs.prerelease, rhs.prerelease) {
    case (nil, nil): return false
    case (nil, .some): return false
    case (.some, nil): return true
    case let (.some(a), .some(b)): return a.localizedStandardCompare(b) == .orderedAscending
    }
  }
}

public enum UpdateRepository {
  public static let infoPlistKey = "SpeakeyUpdateRepository"

  public static func normalized(_ raw: String?) -> String? {
    guard let raw else { return nil }
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("https://github.com/") {
      text = String(text.dropFirst("https://github.com/".count))
    }
    if text.hasSuffix(".git") {
      text = String(text.dropLast(4))
    }
    while text.hasSuffix("/") { text.removeLast() }
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let allowed = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    for part in parts {
      guard !part.isEmpty, part != ".", part != "..",
        part.unicodeScalars.allSatisfy({ allowed.contains($0) })
      else { return nil }
    }
    return "\(parts[0])/\(parts[1])"
  }

  public static func bundled(in bundle: Bundle = .main) -> String? {
    normalized(bundle.object(forInfoDictionaryKey: infoPlistKey) as? String)
  }

  public static func currentVersion(in bundle: Bundle = .main) -> SemanticVersion {
    if let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
      let parsed = SemanticVersion(raw)
    {
      return parsed
    }
    return SemanticVersion(major: 0, minor: 3, patch: 0)
  }

  public static func latestReleaseAPIURL(for repo: String) -> URL? {
    guard let clean = normalized(repo) else { return nil }
    return URL(string: "https://api.github.com/repos/\(clean)/releases/latest")
  }
}

public struct ReleaseManifest: Equatable, Sendable {
  public let tagName: String
  public let version: SemanticVersion
  public let title: String
  public let notes: String
  public let htmlURL: URL
  public let publishedAt: Date?
  public let dmgName: String?
  public let dmgURL: URL?
  public let dmgSize: Int64?
  public let sha256: String?
  public let checksumAssetURL: URL?

  public init(
    tagName: String,
    version: SemanticVersion,
    title: String,
    notes: String,
    htmlURL: URL,
    publishedAt: Date?,
    dmgName: String?,
    dmgURL: URL?,
    dmgSize: Int64?,
    sha256: String?,
    checksumAssetURL: URL?
  ) {
    self.tagName = tagName
    self.version = version
    self.title = title
    self.notes = notes
    self.htmlURL = htmlURL
    self.publishedAt = publishedAt
    self.dmgName = dmgName
    self.dmgURL = dmgURL
    self.dmgSize = dmgSize
    self.sha256 = sha256
    self.checksumAssetURL = checksumAssetURL
  }

  public var canAutoDownload: Bool {
    dmgURL != nil && (sha256 != nil || checksumAssetURL != nil)
  }
}

public enum UpdateState: Equatable, Sendable {
  case idle
  case unconfigured
  case checking
  case upToDate(Date)
  case available(ReleaseManifest)
  case downloading(ReleaseManifest, progress: Double)
  case verifying(ReleaseManifest)
  case readyToInstall(ReleaseManifest, stagedDMG: URL)
  case installing(ReleaseManifest)
  case failed(String)
}

public enum UpdateError: LocalizedError, Equatable, Sendable {
  case unconfigured
  case invalidURL
  case httpError(Int)
  case invalidPayload
  case insecureDownloadURL
  case missingDMG
  case missingChecksum
  case checksumMismatch
  case dmgVerificationFailed(String)
  case invalidBundle(String)
  case nonWritableTarget(String)
  case symlinkDetected

  public var errorDescription: String? {
    switch self {
    case .unconfigured: "尚未配置 GitHub 发布仓库（owner/repo）"
    case .invalidURL: "发布源地址无效"
    case .httpError(let code): "检查更新失败（HTTP \(code)）"
    case .invalidPayload: "版本信息格式无效"
    case .insecureDownloadURL: "拒绝非 HTTPS 安装包链接"
    case .missingDMG: "该版本未附带 macOS DMG 安装包"
    case .missingChecksum: "该版本缺少 SHA-256 校验值，请手动打开发布页核验下载"
    case .checksumMismatch: "安装包 SHA-256 校验不通过，已丢弃文件"
    case .dmgVerificationFailed(let detail): "安装包完整性校验失败：\(detail)"
    case .invalidBundle(let detail): "安装包内应用校验失败：\(detail)"
    case .nonWritableTarget(let detail): detail
    case .symlinkDetected: "更新缓存目录存在符号链接，已拒绝写入"
    }
  }
}

private struct GitHubReleasePayload: Decodable {
  struct Asset: Decodable {
    let name: String
    let browser_download_url: String
    let size: Int64?
    let digest: String?
  }
  let tag_name: String
  let name: String?
  let body: String?
  let html_url: String
  let published_at: String?
  let draft: Bool?
  let prerelease: Bool?
  let assets: [Asset]?
}

public enum ReleaseParser {
  public static func parseGitHubRelease(_ data: Data) throws -> ReleaseManifest {
    let payload: GitHubReleasePayload
    do {
      payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
    } catch {
      throw UpdateError.invalidPayload
    }
    guard let version = SemanticVersion(payload.tag_name),
      let htmlURL = URL(string: payload.html_url),
      htmlURL.scheme?.lowercased() == "https"
    else {
      throw UpdateError.invalidPayload
    }

    let assets = payload.assets ?? []
    let dmgAsset =
      assets.first { $0.name.lowercased() == "speakey-macos-arm64.dmg" }
      ?? assets.first { $0.name.lowercased().hasSuffix(".dmg") }

    var dmgURL: URL?
    if let raw = dmgAsset?.browser_download_url {
      guard let url = URL(string: raw), url.scheme?.lowercased() == "https" else {
        throw UpdateError.insecureDownloadURL
      }
      dmgURL = url
    }

    let checksumAsset = assets.first { asset in
      let lower = asset.name.lowercased()
      if let dmgName = dmgAsset?.name.lowercased(), lower == dmgName + ".sha256" {
        return true
      }
      return lower.hasSuffix(".sha256") || lower == "sha256sums" || lower == "sha256sums.txt"
    }
    var checksumAssetURL: URL?
    if let raw = checksumAsset?.browser_download_url {
      guard let url = URL(string: raw), url.scheme?.lowercased() == "https" else {
        throw UpdateError.insecureDownloadURL
      }
      checksumAssetURL = url
    }

    let inlineDigest =
      extractDigest(fromAssetDigest: dmgAsset?.digest)
      ?? extractSHA256(fromText: payload.body ?? "", preferredFilename: dmgAsset?.name)

    let publishedAt = payload.published_at.flatMap { ISO8601DateFormatter().date(from: $0) }
    let title = (payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
      $0.isEmpty ? nil : $0
    } ?? payload.tag_name

    return ReleaseManifest(
      tagName: payload.tag_name,
      version: version,
      title: title,
      notes: (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
      htmlURL: htmlURL,
      publishedAt: publishedAt,
      dmgName: dmgAsset?.name,
      dmgURL: dmgURL,
      dmgSize: dmgAsset?.size,
      sha256: inlineDigest,
      checksumAssetURL: checksumAssetURL
    )
  }

  public static func extractDigest(fromAssetDigest raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let hex = trimmed.hasPrefix("sha256:") ? String(trimmed.dropFirst("sha256:".count)) : trimmed
    return isValidSHA256Hex(hex) ? hex : nil
  }

  public static func extractSHA256(fromText text: String, preferredFilename: String? = nil) -> String?
  {
    let lines = text.components(separatedBy: .newlines)
    if let preferred = preferredFilename?.lowercased() {
      for line in lines where line.lowercased().contains(preferred) {
        if let hex = firstSHA256Hex(in: line) { return hex }
      }
    }
    for line in lines {
      let lower = line.lowercased()
      if lower.contains("sha256") || lower.contains("sha-256") || lower.contains(".dmg") {
        if let hex = firstSHA256Hex(in: line) { return hex }
      }
    }
    if lines.count <= 2, let hex = firstSHA256Hex(in: text) {
      return hex
    }
    return nil
  }

  private static func firstSHA256Hex(in line: String) -> String? {
    let pattern = #"(?<![0-9a-fA-F])([0-9a-fA-F]{64})(?![0-9a-fA-F])"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(line.startIndex..., in: line)
    guard let match = regex.firstMatch(in: line, range: range),
      let r = Range(match.range(at: 1), in: line)
    else { return nil }
    return String(line[r]).lowercased()
  }

  public static func isValidSHA256Hex(_ hex: String) -> Bool {
    guard hex.count == 64 else { return false }
    return hex.unicodeScalars.allSatisfy {
      ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
    }
  }
}

public protocol DMGVerifier: Sendable {
  func verifyMountedApp(dmgURL: URL, expectedBundleID: String) async throws
}

public struct NativeDMGVerifier: DMGVerifier {
  public init() {}

  public func verifyMountedApp(dmgURL: URL, expectedBundleID: String) async throws {
    try await Task.detached(priority: .utility) {
      try Self.runCommand("/usr/bin/hdiutil", ["verify", dmgURL.path])

      let mountDir = FileManager.default.temporaryDirectory.appending(
        path: "speakey-update-verify-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
      var mounted = false
      defer {
        if mounted {
          _ = try? Self.runCommand("/usr/bin/hdiutil", ["detach", mountDir.path, "-quiet"])
        }
        try? FileManager.default.removeItem(at: mountDir)
      }

      try Self.runCommand(
        "/usr/bin/hdiutil",
        ["attach", dmgURL.path, "-nobrowse", "-noverify", "-readonly", "-mountpoint", mountDir.path]
      )
      mounted = true

      let appURL = mountDir.appending(path: "Speakey.app")
      var isDir: ObjCBool = false
      guard FileManager.default.fileExists(atPath: appURL.path, isDirectory: &isDir), isDir.boolValue
      else {
        throw UpdateError.invalidBundle("DMG 内缺少 Speakey.app")
      }

      let plistURL = appURL.appending(path: "Contents/Info.plist")
      guard let data = try? Data(contentsOf: plistURL),
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
          as? [String: Any],
        let bundleID = plist["CFBundleIdentifier"] as? String,
        bundleID == expectedBundleID
      else {
        throw UpdateError.invalidBundle("应用包标识不匹配")
      }

      try Self.runCommand("/usr/bin/codesign", ["--verify", "--strict", "--deep", appURL.path])

      let binURL = appURL.appending(path: "Contents/MacOS/Speakey")
      let archs = try Self.runCommand("/usr/bin/lipo", ["-archs", binURL.path])
      guard archs.split(whereSeparator: \.isWhitespace).contains("arm64") else {
        throw UpdateError.invalidBundle("安装包不包含 Apple Silicon (arm64) 架构")
      }
    }.value
  }

  @discardableResult
  private static func runCommand(_ executable: String, _ args: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    process.waitUntilExit()
    let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    if process.terminationStatus != 0 {
      let stderr =
        String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      throw UpdateError.dmgVerificationFailed(stderr.isEmpty ? "exit \(process.terminationStatus)" : stderr)
    }
    return stdout
  }
}

private final class HTTPSOnlyDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    guard request.url?.scheme?.lowercased() == "https" else { return nil }
    return request
  }
}

public actor UpdateService {
  private let session: URLSession
  private let cacheRoot: URL
  private let verifier: any DMGVerifier
  private let expectedBundleID: String
  private let redirectDelegate = HTTPSOnlyDelegate()

  public init(
    session: URLSession? = nil,
    cacheRoot: URL? = nil,
    verifier: any DMGVerifier = NativeDMGVerifier(),
    expectedBundleID: String = "app.speakey.mac"
  ) {
    if let session {
      self.session = session
    } else {
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 15
      config.timeoutIntervalForResource = 300
      self.session = URLSession(configuration: config)
    }
    if let cacheRoot {
      self.cacheRoot = cacheRoot
    } else {
      let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first!
      self.cacheRoot = appSupport.appending(path: "Speakey/Updates", directoryHint: .isDirectory)
    }
    self.verifier = verifier
    self.expectedBundleID = expectedBundleID
  }

  public func fetchLatestRelease(repo: String, currentVersion: SemanticVersion) async throws
    -> ReleaseManifest
  {
    guard let url = UpdateRepository.latestReleaseAPIURL(for: repo) else {
      throw UpdateError.unconfigured
    }
    var req = URLRequest(url: url)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    req.setValue("Speakey/\(currentVersion.description)", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await session.data(for: req, delegate: redirectDelegate)
    guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidPayload }
    guard (200..<300).contains(http.statusCode) else { throw UpdateError.httpError(http.statusCode) }
    return try ReleaseParser.parseGitHubRelease(data)
  }

  public func resolveExpectedSHA256(for manifest: ReleaseManifest) async throws -> String {
    if let inline = manifest.sha256 {
      return inline
    }
    guard let checksumURL = manifest.checksumAssetURL else {
      throw UpdateError.missingChecksum
    }
    guard checksumURL.scheme?.lowercased() == "https" else {
      throw UpdateError.insecureDownloadURL
    }
    var req = URLRequest(url: checksumURL)
    req.setValue("Speakey-Updater", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await session.data(for: req, delegate: redirectDelegate)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw UpdateError.missingChecksum
    }
    guard let text = String(data: data, encoding: .utf8),
      let hex = ReleaseParser.extractSHA256(fromText: text, preferredFilename: manifest.dmgName)
    else {
      throw UpdateError.missingChecksum
    }
    return hex
  }

  public func downloadAndVerify(
    manifest: ReleaseManifest,
    onProgress: @Sendable (Double) -> Void
  ) async throws -> URL {
    guard let dmgURL = manifest.dmgURL else { throw UpdateError.missingDMG }
    guard dmgURL.scheme?.lowercased() == "https" else { throw UpdateError.insecureDownloadURL }
    let expectedHash = try await resolveExpectedSHA256(for: manifest)

    let fm = FileManager.default
    try ensureSafeDirectory(cacheRoot)
    let versionDir = cacheRoot.appending(path: manifest.version.description, directoryHint: .isDirectory)
    try ensureSafeDirectory(versionDir)

    let fileName = manifest.dmgName ?? "Speakey-macOS-arm64.dmg"
    let finalURL = versionDir.appending(path: fileName)

    // Reuse an already-downloaded file only if it still passes exact SHA-256 and DMG verification.
    if fm.fileExists(atPath: finalURL.path), !isSymlink(finalURL) {
      if let existingHash = try? sha256File(finalURL), existingHash == expectedHash {
        try await verifier.verifyMountedApp(dmgURL: finalURL, expectedBundleID: expectedBundleID)
        onProgress(1.0)
        return finalURL
      }
      try? fm.removeItem(at: finalURL)
    }

    let partURL = versionDir.appending(path: "\(fileName).\(UUID().uuidString).part")
    defer {
      if fm.fileExists(atPath: partURL.path) {
        try? fm.removeItem(at: partURL)
      }
    }

    var req = URLRequest(url: dmgURL)
    req.setValue("Speakey-Updater", forHTTPHeaderField: "User-Agent")
    let (bytes, response) = try await session.bytes(for: req, delegate: redirectDelegate)
    guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidPayload }
    guard (200..<300).contains(http.statusCode) else { throw UpdateError.httpError(http.statusCode) }
    if let finalScheme = http.url?.scheme?.lowercased(), finalScheme != "https" {
      throw UpdateError.insecureDownloadURL
    }

    let total = max(manifest.dmgSize ?? 0, http.expectedContentLength > 0 ? http.expectedContentLength : 0)
    fm.createFile(atPath: partURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
    let handle = try FileHandle(forWritingTo: partURL)
    defer { try? handle.close() }

    var hasher = SHA256()
    var buffer = Data()
    buffer.reserveCapacity(65_536)
    var written: Int64 = 0
    var lastReported = -1.0

    for try await byte in bytes {
      try Task.checkCancellation()
      buffer.append(byte)
      if buffer.count >= 65_536 {
        try handle.write(contentsOf: buffer)
        hasher.update(data: buffer)
        written += Int64(buffer.count)
        buffer.removeAll(keepingCapacity: true)
        if total > 0 {
          let ratio = min(0.99, Double(written) / Double(total))
          if ratio - lastReported >= 0.02 {
            lastReported = ratio
            onProgress(ratio)
          }
        }
      }
    }
    if !buffer.isEmpty {
      try handle.write(contentsOf: buffer)
      hasher.update(data: buffer)
      written += Int64(buffer.count)
    }
    try handle.synchronize()
    try handle.close()

    let actualHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    guard actualHash == expectedHash else {
      throw UpdateError.checksumMismatch
    }
    onProgress(1.0)

    try await verifier.verifyMountedApp(dmgURL: partURL, expectedBundleID: expectedBundleID)

    if fm.fileExists(atPath: finalURL.path) {
      try fm.removeItem(at: finalURL)
    }
    try fm.moveItem(at: partURL, to: finalURL)
    return finalURL
  }

  /// Validates that `targetBundleURL` is a writable `.app` bundle and spawns a detached helper
  /// that waits for the current PID to exit, swaps the app atomically from the verified DMG,
  /// and relaunches Speakey. Caller should terminate the running app right after this returns.
  public nonisolated static func launchAtomicReplaceHelper(
    stagedDMG: URL,
    targetBundleURL: URL,
    currentPID: Int32
  ) throws {
    let fm = FileManager.default
    guard targetBundleURL.pathExtension == "app" else {
      throw UpdateError.nonWritableTarget("当前运行路径不是标准应用包，请打开安装包手动更新")
    }
    let parentDir = targetBundleURL.deletingLastPathComponent()
    guard fm.isWritableFile(atPath: parentDir.path) else {
      throw UpdateError.nonWritableTarget("当前应用所在目录不可写，请将 Speakey 移至「应用程序」文件夹后重试")
    }
    guard fm.fileExists(atPath: stagedDMG.path) else {
      throw UpdateError.missingDMG
    }

    let script = #"""
      set -eu
      dmg="$1"
      target="$2"
      pid="$3"
      parent=$(dirname "$target")
      name=$(basename "$target")
      i=0
      while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 150 ]; do
        sleep 0.1
        i=$((i + 1))
      done
      mount_dir=$(mktemp -d "/tmp/speakey-install-mnt.XXXXXXXX")
      stage_dir=$(mktemp -d "$parent/.Speakey.update.XXXXXXXX")
      mounted=0
      cleanup() {
        if [ "$mounted" -eq 1 ]; then
          /usr/bin/hdiutil detach "$mount_dir" -quiet >/dev/null 2>&1 || true
        fi
        rm -rf "$mount_dir" "$stage_dir"
      }
      trap cleanup EXIT
      /usr/bin/hdiutil attach "$dmg" -nobrowse -noverify -readonly -mountpoint "$mount_dir" >/dev/null
      mounted=1
      /usr/bin/ditto "$mount_dir/Speakey.app" "$stage_dir/$name"
      /usr/bin/xattr -dr com.apple.quarantine "$stage_dir/$name" >/dev/null 2>&1 || true
      if [ -d "$target" ]; then
        mv "$target" "$stage_dir/old.app"
      fi
      if ! mv "$stage_dir/$name" "$target"; then
        if [ -d "$stage_dir/old.app" ]; then
          mv "$stage_dir/old.app" "$target" || true
        fi
        exit 1
      fi
      /usr/bin/open "$target"
      """#

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", script, "speakey-updater", stagedDMG.path, targetBundleURL.path, "\(currentPID)"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
  }

  private func ensureSafeDirectory(_ url: URL) throws {
    let fm = FileManager.default
    if isSymlink(url) { throw UpdateError.symlinkDetected }
    let parent = url.deletingLastPathComponent()
    if parent.path == cacheRoot.path && isSymlink(parent) {
      throw UpdateError.symlinkDetected
    }
    if !fm.fileExists(atPath: url.path) {
      try fm.createDirectory(
        at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    if isSymlink(url) { throw UpdateError.symlinkDetected }
  }

  private func isSymlink(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]) else { return false }
    return values.isSymbolicLink == true
  }

  private func sha256File(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 65_536) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
