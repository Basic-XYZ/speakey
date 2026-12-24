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
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= ASRRouter.byteLimit else {
      throw SpeechError.invalid
    }
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try checkDirectory()
    var wav = Data("RIFF".utf8)
    func write<T: FixedWidthInteger>(_ number: T) {
      withUnsafeBytes(of: number.littleEndian) { wav.append(contentsOf: $0) }
    }
    write(UInt32(36 + pcm.count))
    wav.append(contentsOf: "WAVEfmt ".utf8)
    write(UInt32(16))
    write(UInt16(1))
    write(UInt16(1))
    write(UInt32(16_000))
    write(UInt32(32_000))
    write(UInt16(2))
    write(UInt16(16))
    wav.append(contentsOf: "data".utf8)
    write(UInt32(pcm.count))
    wav.append(pcm)
    try wav.write(to: root.appending(path: id.uuidString + ".wav"), options: .atomic)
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
