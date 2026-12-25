import Foundation

public struct ArchiveUsage: Sendable, Equatable {
  public init() {}
  public var count = 0
  public var bytes: Int64 = 0
  public var size: String { String(format: "%.1f MB", Double(bytes) / 1_000_000) }
}

public actor AudioArchiveStore {
  private let root: URL
  private let fm = FileManager.default
  public init(root: URL = URL.applicationSupportDirectory.appending(path: "Speakey/Recordings")) {
    self.root = root
  }

  private func checkDirectory() throws {
    let info = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
    guard info.isDirectory == true, info.isSymbolicLink != true else {
      throw CocoaError(.fileReadNoPermission)
    }
  }
  public func save(_ pcm: Data, id: UUID) throws {
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= StreamingAudioVault.maxPCMBytes
    else {
      throw SpeechError.invalid
    }
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try checkDirectory()
    var wav = StreamingAudioVault.makeWAVHeader(pcmByteCount: pcm.count)
    wav.append(pcm)
    try wav.write(to: root.appending(path: id.uuidString + ".wav"), options: .atomic)
  }

  public func url(for id: UUID) -> URL {
    root.appending(path: id.uuidString + ".wav")
  }

  public func exists(id: UUID) -> Bool {
    let file = url(for: id)
    guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else { return false }
    return info.isRegularFile == true && info.isSymbolicLink != true
  }

  public func loadPCM(id: UUID, byteOffset: Int = 0) throws -> Data {
    try checkDirectory()
    return try StreamingAudioVault.readPCM(from: url(for: id), byteOffset: byteOffset)
  }

  public func remove(id: UUID) {
    try? fm.removeItem(at: url(for: id))
  }

  public func recoverOrphanedParts() -> [VaultArtifact] {
    StreamingAudioVault.recoverOrphanedParts(in: root)
  }

  public func createVault(id: UUID = UUID()) throws -> StreamingAudioVault {
    try StreamingAudioVault(id: id, root: root)
  }

  public func usage() throws -> ArchiveUsage { try scan(removing: false, before: nil) }
  public func clear(before cutoff: Date? = nil) throws -> ArchiveUsage {
    try scan(removing: true, before: cutoff)
  }
  private func scan(removing: Bool, before cutoff: Date?) throws -> ArchiveUsage {
    var usage = ArchiveUsage()
    guard fm.fileExists(atPath: root.path) else { return usage }
    try checkDirectory()
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
    ]
    for file in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) {
      guard file.pathExtension == "wav",
        UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
      else { continue }
      let info = try file.resourceValues(forKeys: keys)
      guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
      if let cutoff, (info.contentModificationDate ?? .distantFuture) >= cutoff { continue }
      if removing { try fm.removeItem(at: file) }
      usage.bytes += Int64(info.fileSize ?? 0)
      usage.count += 1
    }
    return usage
  }
}
