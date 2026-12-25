import Foundation

public struct VaultArtifact: Sendable, Equatable {
  public let id: UUID
  public let url: URL
  public let pcmBytes: Int
  public let durationSeconds: Double

  public init(id: UUID, url: URL, pcmBytes: Int, durationSeconds: Double) {
    self.id = id
    self.url = url
    self.pcmBytes = pcmBytes
    self.durationSeconds = durationSeconds
  }
}

/// Crash-safe streaming WAV vault (`16 kHz / 16-bit / mono PCM`).
///
/// Writes incoming PCM chunks incrementally to `<id>.part.wav` on a dedicated serial I/O queue
/// decoupled from any network ASR backpressure. Even if Wi-Fi drops, a WebSocket disconnects,
/// or the process crashes mid-speech, the captured audio remains safely on disk and can be
/// recovered on next launch or retranscribed on demand.
public final class StreamingAudioVault: @unchecked Sendable {
  /// Supports continuous long-form dictation up to 10 minutes (`600 s × 32,000 B/s = 19.2 MB`).
  public static let maxDurationSeconds = 600
  public static let bytesPerSecond = 16_000 * 2
  public static let maxPCMBytes = maxDurationSeconds * bytesPerSecond
  public static let wavHeaderSize = 44

  public let id: UUID
  public let root: URL
  private let partURL: URL
  private let finalURL: URL
  private let queue = DispatchQueue(label: "app.speakey.mac.audiovault", qos: .utility)
  private let lock = NSLock()

  private var handle: FileHandle?
  private var pendingBuffer = Data()
  private var writtenPCMBytes = 0
  private var totalPCMBytes = 0
  private var closed = false
  private var failed = false

  public var capturedBytes: Int {
    lock.lock()
    defer { lock.unlock() }
    return totalPCMBytes
  }

  public init(
    id: UUID = UUID(),
    root: URL = URL.applicationSupportDirectory.appending(path: "Speakey/Recordings")
  ) throws {
    self.id = id
    self.root = root
    self.partURL = root.appending(path: id.uuidString + ".part.wav")
    self.finalURL = root.appending(path: id.uuidString + ".wav")

    let fm = FileManager.default
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let dirInfo = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
    guard dirInfo.isDirectory == true, dirInfo.isSymbolicLink != true else {
      throw CocoaError(.fileReadNoPermission)
    }

    let header = Self.makeWAVHeader(pcmByteCount: 0)
    guard fm.createFile(atPath: partURL.path, contents: header, attributes: [.posixPermissions: 0o600])
    else {
      throw CocoaError(.fileWriteUnknown)
    }
    let fh = try FileHandle(forWritingTo: partURL)
    try fh.seekToEnd()
    self.handle = fh
    self.pendingBuffer.reserveCapacity(16_384)
  }

  deinit {
    try? handle?.close()
  }

  /// Appends 16kHz Int16 mono PCM bytes asynchronously without blocking the audio render thread.
  /// Returns the new cumulative byte count (clamped to `maxPCMBytes`).
  @discardableResult
  public func append(_ pcm: Data) -> Int {
    guard !pcm.isEmpty else { return capturedBytes }
    lock.lock()
    guard !closed, !failed else {
      let current = totalPCMBytes
      lock.unlock()
      return current
    }
    let remaining = Self.maxPCMBytes - totalPCMBytes
    let usableCount = min(pcm.count, remaining) & ~1
    guard usableCount > 0 else {
      let current = totalPCMBytes
      lock.unlock()
      return current
    }
    let slice = usableCount == pcm.count ? pcm : Data(pcm.prefix(usableCount))
    totalPCMBytes += usableCount
    let newTotal = totalPCMBytes
    lock.unlock()

    queue.async { [weak self] in
      self?.writeOnQueue(slice)
    }
    return newTotal
  }

  /// Flushes buffered PCM, patches the WAV header sizes, and atomically promotes `.part.wav` -> `.wav`.
  /// If `discard` is true or captured audio is empty, removes the temporary file and returns `nil`.
  public func finalize(discard: Bool = false) -> VaultArtifact? {
    lock.lock()
    if closed {
      lock.unlock()
      return nil
    }
    closed = true
    lock.unlock()

    var artifact: VaultArtifact?
    queue.sync {
      defer {
        try? self.handle?.close()
        self.handle = nil
        self.pendingBuffer.removeAll(keepingCapacity: false)
      }
      if !discard, !self.failed, let fh = self.handle {
        if !self.pendingBuffer.isEmpty {
          do {
            try fh.write(contentsOf: self.pendingBuffer)
            self.writtenPCMBytes += self.pendingBuffer.count
            self.pendingBuffer.removeAll(keepingCapacity: false)
          } catch {
            self.failed = true
          }
        }
      }

      guard !discard, !self.failed, self.writtenPCMBytes > 0, let fh = self.handle else {
        try? FileManager.default.removeItem(at: self.partURL)
        return
      }

      do {
        try fh.seek(toOffset: 0)
        try fh.write(contentsOf: Self.makeWAVHeader(pcmByteCount: self.writtenPCMBytes))
        try fh.synchronize()
        try fh.close()
        self.handle = nil
        if FileManager.default.fileExists(atPath: self.finalURL.path) {
          try FileManager.default.removeItem(at: self.finalURL)
        }
        try FileManager.default.moveItem(at: self.partURL, to: self.finalURL)
        artifact = VaultArtifact(
          id: self.id,
          url: self.finalURL,
          pcmBytes: self.writtenPCMBytes,
          durationSeconds: Double(self.writtenPCMBytes) / Double(Self.bytesPerSecond)
        )
      } catch {
        // Keep the `.part.wav` intact so startup recovery can still salvage it if move failed.
      }
    }
    return artifact
  }

  /// Reads raw 16kHz Int16 PCM bytes from a finalized (or repaired) WAV file starting at `byteOffset`.
  public static func readPCM(from wavURL: URL, byteOffset: Int = 0) throws -> Data {
    let info = try wavURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink != true else {
      throw CocoaError(.fileReadNoPermission)
    }
    let data = try Data(contentsOf: wavURL, options: .mappedIfSafe)
    guard data.count > wavHeaderSize, data.prefix(4) == Data("RIFF".utf8) else {
      throw SpeechError.invalid
    }
    let clampedOffset = max(0, byteOffset & ~1)
    let start = wavHeaderSize + clampedOffset
    guard start < data.count else { return Data() }
    let pcmCount = (data.count - start) & ~1
    return Data(data[start..<(start + pcmCount)])
  }

  /// Scans `root` for `.part.wav` files left behind by an abrupt crash or power loss,
  /// repairs their WAV headers in place, promotes valid recordings (>= 0.2s) to `<id>.wav`,
  /// and discards empty/tiny stub files.
  public static func recoverOrphanedParts(
    in root: URL = URL.applicationSupportDirectory.appending(path: "Speakey/Recordings")
  ) -> [VaultArtifact] {
    let fm = FileManager.default
    guard fm.fileExists(atPath: root.path) else { return [] }
    guard
      let dirInfo = try? root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
      dirInfo.isDirectory == true, dirInfo.isSymbolicLink != true,
      let files = try? fm.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    else { return [] }

    var recovered: [VaultArtifact] = []
    for file in files {
      let name = file.lastPathComponent
      guard name.hasSuffix(".part.wav") else { continue }
      let stem = String(name.dropLast(".part.wav".count))
      guard let id = UUID(uuidString: stem) else { continue }
      guard
        let info = try? file.resourceValues(
          forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
        info.isRegularFile == true, info.isSymbolicLink != true
      else { continue }

      let fileSize = info.fileSize ?? 0
      let rawPCMBytes = max(0, (fileSize - wavHeaderSize) & ~1)
      // Ignore tiny <0.2s stubs (e.g. cancelled right after keypress).
      guard rawPCMBytes >= bytesPerSecond / 5 else {
        try? fm.removeItem(at: file)
        continue
      }

      let targetURL = root.appending(path: id.uuidString + ".wav")
      do {
        let fh = try FileHandle(forUpdating: file)
        defer { try? fh.close() }
        try fh.truncate(atOffset: UInt64(wavHeaderSize + rawPCMBytes))
        try fh.seek(toOffset: 0)
        try fh.write(contentsOf: makeWAVHeader(pcmByteCount: rawPCMBytes))
        try fh.synchronize()
        try fh.close()
        if fm.fileExists(atPath: targetURL.path) {
          try fm.removeItem(at: targetURL)
        }
        try fm.moveItem(at: file, to: targetURL)
        recovered.append(
          VaultArtifact(
            id: id,
            url: targetURL,
            pcmBytes: rawPCMBytes,
            durationSeconds: Double(rawPCMBytes) / Double(bytesPerSecond)
          ))
      } catch {
        continue
      }
    }
    return recovered
  }

  public static func makeWAVHeader(pcmByteCount: Int) -> Data {
    let clamped = UInt32(min(max(0, pcmByteCount), Int(UInt32.max - 36)))
    var wav = Data()
    wav.reserveCapacity(wavHeaderSize)
    wav.append(contentsOf: "RIFF".utf8)
    func write<T: FixedWidthInteger>(_ number: T) {
      withUnsafeBytes(of: number.littleEndian) { wav.append(contentsOf: $0) }
    }
    write(UInt32(36) + clamped)
    wav.append(contentsOf: "WAVEfmt ".utf8)
    write(UInt32(16))
    write(UInt16(1))
    write(UInt16(1))
    write(UInt32(16_000))
    write(UInt32(32_000))
    write(UInt16(2))
    write(UInt16(16))
    wav.append(contentsOf: "data".utf8)
    write(clamped)
    return wav
  }

  private func writeOnQueue(_ slice: Data) {
    guard !failed, let fh = handle else { return }
    pendingBuffer.append(slice)
    // Flush every ~0.5s (16 KB) so even sudden crashes lose at most 0.5s while avoiding syscall storms.
    guard pendingBuffer.count >= 16_000 else { return }
    do {
      try fh.write(contentsOf: pendingBuffer)
      writtenPCMBytes += pendingBuffer.count
      pendingBuffer.removeAll(keepingCapacity: true)
    } catch {
      lock.lock()
      failed = true
      lock.unlock()
    }
  }
}
