import AppKit
import ApplicationServices
import Synchronization

enum PlaybackStatus: Equatable {
  case playing(pid_t)
  case paused(pid_t)
  case unknown
}
protocol PlaybackDevice {
  func current() -> PlaybackStatus
  func command(play: Bool, pid: pid_t) -> Bool
}

// All state and player queries are confined to PlaybackQueue's serial worker.
final class MediaPlaybackController {
  enum Action { case paused, idle, duck }
  private let device: any PlaybackDevice
  private var owner: pid_t?
  var pausedBySpeakey: Bool { owner != nil }
  init(device: any PlaybackDevice) { self.device = device }
  func begin(stillRecording: () -> Bool = { true }) -> Action {
    guard owner == nil else { return .paused }
    switch device.current() {
    case .unknown: return .duck
    case .paused: return .idle
    case .playing(let pid):
      guard stillRecording() else { return .idle }
      guard device.command(play: false, pid: pid) else { return .duck }
      // MediaRemote may accept a command without applying it. Confirm before taking ownership.
      for attempt in 0..<3 {
        if device.current() == .paused(pid) {
          owner = pid
          return .paused
        }
        if attempt < 2 { Thread.sleep(forTimeInterval: 0.035) }
      }
      return .duck
    }
  }
  func end() {
    guard let pid = owner else { return }
    owner = nil
    guard device.current() == .paused(pid) else { return }
    _ = device.command(play: true, pid: pid)
  }
}

public final class PlaybackQueue: @unchecked Sendable {
  private let queue = DispatchQueue(label: "app.speakey.playback")
  private let controller = MediaPlaybackController(device: SystemPlayer())
  private let ticket = Mutex<UUID?>(nil)
  public init() {}
  public func begin(duck: @escaping @MainActor @Sendable () -> Void) {
    let id = UUID()
    ticket.withLock { $0 = id }
    queue.async { [self] in
      guard ticket.withLock({ $0 == id }) else { return }
      if controller.begin(stillRecording: { ticket.withLock { $0 == id } }) == .duck {
        Task { @MainActor in
          if self.ticket.withLock({ $0 == id }) { duck() }
        }
      }
    }
  }
  public func end(wait: Bool = false) {
    ticket.withLock { $0 = nil }
    if wait { queue.sync { controller.end() } } else { queue.async { [self] in controller.end() } }
  }
}

// Only address already running processes by PID. Never request Automation permission or launch apps.
private final class SystemPlayer: PlaybackDevice {
  private var directSuite: String?
  private let remote = MediaRemote()
  private func event(_ pid: pid_t, _ suite: String, _ verb: String) -> NSAppleEventDescriptor? {
    let target = NSAppleEventDescriptor(processIdentifier: pid)
    guard let address = target.aeDesc,
      AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, false) == noErr
    else { return nil }
    func code(_ name: String) -> UInt32 { name.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
    let request = NSAppleEventDescriptor(
      eventClass: code(suite), eventID: code(verb),
      targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: 0)
    if verb == "getd" {
      let spec = NSAppleEventDescriptor.record()
      spec.setDescriptor(
        NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: AEKeyword(keyAEDesiredClass))
      spec.setDescriptor(
        NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: AEKeyword(keyAEKeyForm))
      spec.setDescriptor(
        NSAppleEventDescriptor(typeCode: code("pPlS")), forKeyword: AEKeyword(keyAEKeyData))
      spec.setDescriptor(.null(), forKeyword: AEKeyword(keyAEContainer))
      guard let property = spec.coerce(toDescriptorType: typeObjectSpecifier) else { return nil }
      request.setParam(property, forKeyword: keyDirectObject)
    }
    guard
      let reply = try? request.sendEvent(options: [.waitForReply, .neverInteract], timeout: 0.15),
      (reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0) == 0
    else { return nil }
    return reply
  }
  func current() -> PlaybackStatus {
    directSuite = nil
    for id in ["com.apple.Music", "com.spotify.client"] {
      for app in NSRunningApplication.runningApplications(withBundleIdentifier: id)
      where !app.isTerminated {
        let pid = app.processIdentifier
        guard
          let state = event(pid, "core", "getd")?.paramDescriptor(forKeyword: keyDirectObject)?
            .enumCodeValue
        else { continue }
        let suite = id == "com.apple.Music" ? "hook" : "spfy"
        if state == 0x6b50_5350 {
          directSuite = suite
          return .playing(pid)
        }  // kPSP
        if state == 0x6b50_5370, pid == pausedPID {
          directSuite = suite
          return .paused(pid)
        }
      }
    }
    return remote.current()
  }
  private var pausedPID: pid_t?
  func command(play: Bool, pid: pid_t) -> Bool {
    guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
      return false
    }
    if let directSuite {
      let ok = event(pid, directSuite, play ? "Play" : "Paus") != nil
      pausedPID = !play && ok ? pid : nil
      return ok
    }
    return remote.send(play: play, pid: pid)
  }
}

private final class MediaRemote {
  typealias PIDQuery = @convention(c) (DispatchQueue, @convention(block) (pid_t) -> Void) -> Void
  typealias StateQuery = @convention(c) (DispatchQueue, @convention(block) (Bool) -> Void) -> Void
  typealias Command = @convention(c) (Int32, CFDictionary?) -> Bool
  private lazy var handle = dlopen(
    "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
  private func symbol<T>(_ name: String, _: T.Type) -> T? {
    guard let handle, let address = dlsym(handle, name) else { return nil }
    return unsafeBitCast(address, to: T.self)
  }
  private func query<T: Sendable>(_ start: (@escaping @Sendable (T) -> Void) -> Void) -> T? {
    let value = Mutex<T?>(nil)
    let done = DispatchSemaphore(value: 0)
    start { answer in
      value.withLock { $0 = answer }
      done.signal()
    }
    guard done.wait(timeout: .now() + 0.12) == .success else { return nil }
    return value.withLock { $0 }
  }
  private func player() -> pid_t? {
    guard let get = symbol("MRMediaRemoteGetNowPlayingApplicationPID", PIDQuery.self) else {
      return nil
    }
    return query { get(.global(), $0) }
  }
  func current() -> PlaybackStatus {
    guard let pid = player(), pid > 0,
      let get = symbol("MRMediaRemoteGetNowPlayingApplicationIsPlaying", StateQuery.self),
      let playing: Bool = query({ get(.global(), $0) }), player() == pid
    else { return .unknown }
    return playing ? .playing(pid) : .paused(pid)
  }
  func send(play: Bool, pid: pid_t) -> Bool {
    guard let send = symbol("MRMediaRemoteSendCommand", Command.self), player() == pid,
      let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated
    else { return false }
    return send(play ? 0 : 1, nil)
  }
}
