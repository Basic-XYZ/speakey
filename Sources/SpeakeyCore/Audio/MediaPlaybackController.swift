import AppKit
import ApplicationServices
import CoreAudio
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
  // Read-only diagnostic on the same worker as begin/end. Never issues transport commands.
  func probe() -> MediaPlaybackController.Action {
    queue.sync { controller.begin(stillRecording: { false }) }
  }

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
  private enum Mode { case appleEvent(String), axMenu(pid_t, String), mediaRemoteProcess(pid_t, String), mediaRemote }
  private static let nativePlayers: Set<String> = [
    "com.apple.music", "com.spotify.client", "com.tencent.qqmusicmac", "com.netease.163music",
    "com.apple.podcasts", "com.apple.tv", "com.colliderli.iina", "org.videolan.vlc",
  ]
  private static let mediaApps: Set<String> = nativePlayers.union([
    "com.google.chrome", "com.apple.safari", "com.apple.webkit", "com.microsoft.edgemac",
    "company.thebrowser.browser", "company.thebrowser.dia", "org.mozilla.firefox",
    "com.brave.browser", "com.apple.quicktimeplayerx", "com.luna.music", "com.bytedance.soda",
    "com.kugou.mac", "cn.kuwo.kuwomusic", "com.bilibili.app.mac", "tv.danmaku.bili",
  ])
  private var mode: Mode?
  private var pausedPID: pid_t?
  private var pausedBundle: String?
  private let remote = MediaRemote()

  private static func matches(_ bundleID: String, in set: Set<String>) -> Bool {
    let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !lower.isEmpty else { return false }
    return set.contains { lower == $0 || lower.hasPrefix($0 + ".") }
  }

  private static func runningOutputProcesses() -> [(pid: pid_t, bundleID: String)] {
    let ownPID = getpid()
    var listAddr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(
        AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &size) == noErr,
      size >= UInt32(MemoryLayout<AudioObjectID>.size)
    else { return [] }
    let count = Int(size) / MemoryLayout<AudioObjectID>.size
    var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &size, &ids) == noErr
    else { return [] }
    var out = [(pid_t, String)]()
    for obj in ids where obj != kAudioObjectUnknown {
      var runAddr = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunningOutput,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var running: UInt32 = 0
      var runSize = UInt32(MemoryLayout<UInt32>.size)
      guard AudioObjectGetPropertyData(obj, &runAddr, 0, nil, &runSize, &running) == noErr,
        running != 0
      else { continue }
      var pidAddr = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyPID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var pid: pid_t = 0
      var pidSize = UInt32(MemoryLayout<pid_t>.size)
      guard AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
        pid > 0, pid != ownPID
      else { continue }
      var bidAddr = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyBundleID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var rawPtr: UnsafeRawPointer?
      var bidSize = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
      let ok = withUnsafeMutablePointer(to: &rawPtr) {
        AudioObjectGetPropertyData(obj, &bidAddr, 0, nil, &bidSize, $0) == noErr
      }
      if ok, let rawPtr {
        let bundle = (Unmanaged<CFString>.fromOpaque(rawPtr).takeRetainedValue() as String)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        if !bundle.isEmpty { out.append((pid, bundle)) }
      }
    }
    return out
  }

  private enum AXPlayState { case playing, paused, unknown }
  private static func axMenuControl(pid: pid_t, clickWhen desired: AXPlayState?) -> AXPlayState {
    guard pid > 0, AXIsProcessTrusted() else { return .unknown }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.025)
    var barRef: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef) == .success,
      let bar = barRef, CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { return .unknown }
    var topRef: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        bar as! AXUIElement, kAXChildrenAttribute as CFString, &topRef) == .success,
      let topItems = topRef as? [AXUIElement]
    else { return .unknown }
    let pauseTitles: Set<String> = ["暂停", "暂停播放", "pause"]
    let playTitles: Set<String> = ["播放", "开始播放", "继续播放", "play", "resume"]
    for top in topItems.dropFirst() {
      var subsRef: CFTypeRef?
      guard AXUIElementCopyAttributeValue(top, kAXChildrenAttribute as CFString, &subsRef) == .success,
        let subs = subsRef as? [AXUIElement]
      else { continue }
      for sub in subs {
        var itemsRef: CFTypeRef?
        guard
          AXUIElementCopyAttributeValue(sub, kAXChildrenAttribute as CFString, &itemsRef) == .success,
          let items = itemsRef as? [AXUIElement]
        else { continue }
        for item in items {
          var childRef: CFTypeRef?
          if AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &childRef) == .success,
            let children = childRef as? [AXUIElement], !children.isEmpty
          {
            continue
          }
          var enabledRef: CFTypeRef?
          if AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success,
            let enabled = enabledRef as? Bool, !enabled
          {
            continue
          }
          var titleRef: CFTypeRef?
          guard
            AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
            let raw = titleRef as? String
          else { continue }
          var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
          while clean.hasSuffix("…") || clean.hasSuffix(".") { clean.removeLast() }
          let lower = clean.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          let state: AXPlayState =
            pauseTitles.contains(lower) ? .playing : playTitles.contains(lower) ? .paused : .unknown
          guard state != .unknown else { continue }
          if let desired, state == desired {
            _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
          }
          return state
        }
      }
    }
    return .unknown
  }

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
    // 1. Direct AppleEvent fast path for Apple Music / Spotify if Automation already authorized.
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
          mode = .appleEvent(suite)
          return .playing(pid)
        }
        if state == 0x6b50_5370, pid == pausedPID {
          mode = .appleEvent(suite)
          return .paused(pid)
        }
      }
    }
    // 2. macOS 14.2+ CoreAudio per-process output detection (works on QQMusic, NetEase, Chrome, Safari, etc.).
    let running = Self.runningOutputProcesses()
    if let pid = pausedPID, let bundle = pausedBundle {
      let stillOutputting = running.contains { $0.bundleID.lowercased() == bundle.lowercased() }
      if !stillOutputting {
        return .paused(pid)
      }
    }
    for proc in running where Self.matches(proc.bundleID, in: Self.nativePlayers) {
      let axState = Self.axMenuControl(pid: proc.pid, clickWhen: nil)
      if axState == .playing {
        mode = .axMenu(proc.pid, proc.bundleID)
        return .playing(proc.pid)
      }
      if axState == .paused {
        return .paused(proc.pid)
      }
    }
    if let proc = running.first(where: { Self.matches($0.bundleID, in: Self.mediaApps) }) {
      mode = .mediaRemoteProcess(proc.pid, proc.bundleID)
      return .playing(proc.pid)
    }
    // 3. Legacy MediaRemote fallback.
    mode = .mediaRemote
    return remote.current()
  }

  func command(play: Bool, pid: pid_t) -> Bool {
    switch mode {
    case .appleEvent(let suite):
      guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
        return false
      }
      let ok = event(pid, suite, play ? "Play" : "Paus") != nil
      pausedPID = !play && ok ? pid : nil
      pausedBundle = nil
      return ok
    case .axMenu(let targetPID, let bundle):
      let expected: AXPlayState = play ? .paused : .playing
      let observed = Self.axMenuControl(pid: targetPID, clickWhen: expected)
      let ok = observed == expected
      pausedPID = !play && ok ? targetPID : nil
      pausedBundle = !play && ok ? bundle : nil
      return ok
    case .mediaRemoteProcess(let targetPID, let bundle):
      let ok = remote.sendRaw(play: play)
      pausedPID = !play && ok ? targetPID : nil
      pausedBundle = !play && ok ? bundle : nil
      return ok
    case .mediaRemote, .none:
      guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
        return false
      }
      return remote.send(play: play, pid: pid)
    }
  }
}

// The framework may retain a copied block beyond both the C call and our deadline.
private final class ReplyBox<T: Sendable>: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private let state = Mutex<(closed: Bool, value: T?)>((false, nil))

  func receive(_ value: T) {
    state.withLock {
      guard !$0.closed else { return }
      $0 = (true, value)
      done.signal()
    }
  }

  func wait(_ timeout: DispatchTimeInterval) -> T? {
    let received = done.wait(timeout: .now() + timeout) == .success
    return state.withLock {
      $0.closed = true
      return received ? $0.value : nil
    }
  }
}

final class MediaRemote {
  typealias PIDQuery =
    @convention(c) (DispatchQueue, @escaping @convention(block) (pid_t) -> Void) -> Void
  typealias StateQuery =
    @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
  typealias Command = @convention(c) (Int32, CFDictionary?) -> Bool
  // Immutable process-lifetime handle. Never unload code while a reply may be pending.
  private nonisolated(unsafe) static let handle = dlopen(
    "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
  private static func symbol<T>(_ name: String, _: T.Type) -> T? {
    guard let handle, let address = dlsym(handle, name) else { return nil }
    return unsafeBitCast(address, to: T.self)
  }
  static func query<T: Sendable>(
    timeout: DispatchTimeInterval = .milliseconds(120),
    _ start: (@escaping @Sendable (T) -> Void) -> Void
  ) -> T? {
    let box = ReplyBox<T>()
    start { box.receive($0) }
    return box.wait(timeout)
  }

  static let pidQuery = symbol("MRMediaRemoteGetNowPlayingApplicationPID", PIDQuery.self)

  static let stateQuery = symbol("MRMediaRemoteGetNowPlayingApplicationIsPlaying", StateQuery.self)

  private func player() -> pid_t? {
    guard let get = Self.pidQuery else { return nil }
    return Self.query { get(.global(), $0) }
  }
  func current() -> PlaybackStatus {
    guard let pid = player(), pid > 0,
      let get = Self.stateQuery,
      let playing: Bool = Self.query({ get(.global(), $0) }), player() == pid
    else { return .unknown }
    return playing ? .playing(pid) : .paused(pid)
  }
  func sendRaw(play: Bool) -> Bool {
    guard let send = Self.symbol("MRMediaRemoteSendCommand", Command.self) else { return false }
    return send(play ? 0 : 1, nil)
  }
  func send(play: Bool, pid: pid_t) -> Bool {
    guard let send = Self.symbol("MRMediaRemoteSendCommand", Command.self), player() == pid,
      let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated
    else { return false }
    return send(play ? 0 : 1, nil)
  }
}
