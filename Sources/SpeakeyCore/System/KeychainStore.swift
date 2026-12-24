import CryptoKit
import Darwin
import Foundation

/// Kept for source compatibility. Credentials are local plaintext protected by POSIX permissions.
public struct KeychainStore: Sendable {
  private static let lock = NSLock()
  let fileURL: URL

  public init(service: String = "app.speakey.credentials") {
    let directory: URL
    if service == "app.speakey.credentials" {
      directory = URL.applicationSupportDirectory.appending(path: "Speakey")
    } else {
      // Treat even path separators and case variants as opaque service identifiers.
      let id = SHA256.hash(data: Data(service.utf8)).map { String(format: "%02x", $0) }.joined()
      directory = FileManager.default.temporaryDirectory.appending(path: "Speakey-" + id)
    }
    fileURL = directory.appending(path: "credentials.json")
  }

  public func read(_ name: String) throws -> String? {
    try withDirectory { try load(in: $0)[name] }
  }

  public func configured(_ name: String) -> Bool {
    guard let value = try? read(name) else { return false }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public func set(_ name: String, _ value: String) throws {
    try update(name, value)
  }

  public func remove(_ name: String) throws {
    try update(name, nil)
  }

  private func update(_ name: String, _ value: String?) throws {
    try withDirectory { directory in
      var accounts = try load(in: directory)
      guard accounts[name] != value else { return }
      accounts[name] = value
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let data = try encoder.encode(accounts)
      let temp = ".credentials-" + UUID().uuidString
      let fd = openat(directory, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw posixError() }
      var committed = false
      defer {
        close(fd)
        if !committed { unlinkat(directory, temp, 0) }
      }
      guard fchmod(fd, 0o600) == 0 else { throw posixError() }
      try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
      guard fsync(fd) == 0,
        renameat(directory, temp, directory, fileURL.lastPathComponent) == 0
      else { throw posixError() }
      committed = true
    }
  }

  // Hold the lock across read-modify-rename, including calls from other store instances.
  // Pin the parent descriptor so swapping its path cannot redirect any subsequent I/O.
  private func withDirectory<T>(_ body: (Int32) throws -> T) throws -> T {
    try Self.lock.withLock {
      let path = fileURL.deletingLastPathComponent().path
      guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw posixError() }
      let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { throw posixError() }
      defer { close(fd) }
      try secure(fd, directory: true)
      return try body(fd)
    }
  }

  private func secure(_ fd: Int32, directory: Bool) throws {
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw posixError() }
    guard info.st_uid == geteuid(),
      directory || (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
    else { throw POSIXError(.EACCES) }
    let mode: mode_t = directory ? 0o700 : 0o600
    if info.st_mode & 0o7777 != mode, fchmod(fd, mode) != 0 { throw posixError() }
  }

  private func load(in directory: Int32) throws -> [String: String] {
    let fd = openat(
      directory, fileURL.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ENOENT { return [:] }
      throw posixError()
    }
    defer { close(fd) }
    try secure(fd, directory: false)
    let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
    do {
      return try JSONDecoder().decode([String: String].self, from: data)
    } catch {
      throw CocoaError(.fileReadCorruptFile)
    }
  }

  private func posixError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
