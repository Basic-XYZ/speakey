import CryptoKit
import Darwin
import Foundation

public struct ModelMeta: Sendable, Equatable {
  public var id: OfflineModelID = .senseVoice
  public let directory: URL
  public let bytes: Int64
}
public enum ModelState: Sendable, Equatable {
  case absent
  case downloading(Double)
  case verifying
  case ready(ModelMeta)
  case failed(String)
}
public enum ModelError: LocalizedError {
  case busy, source, space, checksum, download
  public var errorDescription: String? {
    switch self {
    case .busy: "模型管理任务正在进行"
    case .source: "请输入 HTTPS 模型目录地址"
    case .space: "可用磁盘空间不足"
    case .checksum: "模型文件大小或 SHA-256 校验失败"
    case .download: "下载失败，请检查网络与镜像地址"
    }
  }
}
struct ModelFile: Sendable {
  let name: String, size: Int64, digest: String
}
private final class DownloadProgress: NSObject, URLSessionDownloadDelegate {
  let tick: @Sendable (Int64) -> Void
  init(_ tick: @escaping @Sendable (Int64) -> Void) { self.tick = tick }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {}
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) { tick(totalBytesWritten) }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(request.url?.scheme == "https" ? request : nil)
  }
}
public actor OfflineModelManager {
  public static let source =
    "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07"
  static let manifest = [
    ModelFile(
      name: "model.int8.onnx", size: 239_233_841,
      digest: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"),
    ModelFile(
      name: "tokens.txt", size: 315894,
      digest: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc"),
  ]
  typealias Fetch = @Sendable (URL, URL, @escaping @Sendable (Int64) -> Void) async throws -> Void
  typealias Hash = @Sendable (URL) async throws -> String
  private let root: URL, files: [ModelFile], fetch: Fetch, digest: Hash,
    space: @Sendable (URL) throws -> Int64
  private let modelID: OfflineModelID
  private var target: URL { root.appending(path: modelID.rawValue) }
  private let fm = FileManager.default
  private var work: Task<ModelMeta, Error>?
  private var generation = UUID()
  public private(set) var state = ModelState.absent
  public private(set) var installed: ModelMeta?
  public init(id: OfflineModelID = .senseVoice) {
    modelID = id
    root = URL.applicationSupportDirectory.appending(path: "Speakey/Models")
    files = id.files
    fetch = Self.fetchFile
    digest = Self.hash
    space = {
      try $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage ?? 0
    }
  }
  init(
    root: URL, files: [ModelFile], fetch: @escaping Fetch,
    digest: @escaping Hash = OfflineModelManager.hash,
    space: @escaping @Sendable (URL) throws -> Int64 = { _ in Int64.max }
  ) {
    modelID = .senseVoice
    self.root = root
    self.files = files
    self.fetch = fetch
    self.digest = digest
    self.space = space
  }
  private static func fetchFile(
    _ url: URL, _ output: URL, _ tick: @escaping @Sendable (Int64) -> Void
  ) async throws {
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let (temp, response) = try await session.download(from: url, delegate: DownloadProgress(tick))
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      http.url?.scheme == "https"
    else { throw ModelError.download }
    try FileManager.default.moveItem(at: temp, to: output)
  }
  static func hash(_ url: URL) async throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while let part = try handle.read(upToCount: 1024 * 1024), !part.isEmpty {
      try Task.checkCancellation()
      hash.update(data: part)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
  private var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
  private func update(_ written: Int64, _ id: UUID) {
    guard generation == id, case .downloading(let old) = state else { return }
    let progress = min(1, Double(written) / Double(bytes))
    if progress > old { state = .downloading(progress) }
  }
  private func verify(_ directory: URL) async throws {
    state = .verifying
    for file in files {
      try Task.checkCancellation()
      let url = directory.appending(path: file.name)
      let values = try url.resourceValues(forKeys: [
        .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
      ])
      guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
        Int64(size) == file.size, try await digest(url) == file.digest
      else { throw ModelError.checksum }
    }
    try Task.checkCancellation()
  }
  private func install(_ source: String?, _ id: UUID) async throws -> ModelMeta {
    guard let source else {
      try await verify(target)
      return ModelMeta(id: modelID, directory: target, bytes: bytes)
    }
    guard let base = URL(string: source), base.scheme == "https", base.host != nil,
      base.user == nil, base.password == nil, base.query == nil, base.fragment == nil
    else { throw ModelError.source }
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard try space(root) >= bytes + 16 * 1024 * 1024 else { throw ModelError.space }
    let stage = root.appending(path: ".staging-" + id.uuidString)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { if fm.fileExists(atPath: stage.path) { try? fm.removeItem(at: stage) } }
    var completed: Int64 = 0
    for file in files {
      try Task.checkCancellation()
      let offset = completed
      try await fetch(base.appending(path: file.name), stage.appending(path: file.name)) {
        written in
        Task { await self.update(offset + min(written, file.size), id) }
      }
      completed += file.size
    }
    try await verify(stage)
    if fm.fileExists(atPath: target.path) {
      guard renamex_np(stage.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
    } else {
      try fm.moveItem(at: stage, to: target)
    }
    return ModelMeta(id: modelID, directory: target, bytes: bytes)
  }
  private func run(_ source: String?) async throws {
    guard work == nil else { throw ModelError.busy }
    let id = UUID()
    generation = id
    state = source == nil ? .verifying : .downloading(0)
    let task = Task { try await install(source, id) }
    work = task
    defer { work = nil }
    do {
      let meta = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      installed = meta
      state = .ready(meta)
    } catch {
      if task.isCancelled {
        state = installed.map(ModelState.ready) ?? .absent
        throw CancellationError()
      }
      let reason = (error as? ModelError) ?? .download
      state = .failed(reason.localizedDescription)
      throw reason
    }
  }
  public func restore() async throws {
    guard work == nil else { throw ModelError.busy }
    installed = nil
    guard fm.fileExists(atPath: target.path) else {
      state = .absent
      return
    }
    try await run(nil)
  }
  public func download(from source: String? = nil) async throws {
    try await run(source ?? modelID.source)
  }
  public func cancel() { work?.cancel() }
  public func remove() throws {
    guard work == nil else { throw ModelError.busy }
    if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
    installed = nil
    state = .absent
  }
}
