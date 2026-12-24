import AVFoundation
import SpeakeyCore
import SwiftUI

enum Phase: String, CaseIterable {
  case wake = "唤醒"
  case listening = "聆听"
  case polishing = "润色"
  case injected = "完成"
  case offline = "离线"
}
@MainActor @Observable final class Session {
  var prefs: Preferences {
    didSet {
      do { UserDefaults.standard.set(try JSONEncoder().encode(prefs), forKey: "preferences") } catch
      { notice = error.localizedDescription }
    }
  }
  var page = 0
  private(set) var toast = ToastState()
  @ObservationIgnored private var dismissToast: Task<Void, Never>?
  var notice: String {
    get { toast.message }
    set {
      dismissToast?.cancel()
      toast.show(newValue)
      guard let deadline = toast.deadline else { return }
      let ticket = toast.revision
      dismissToast = Task { [weak self] in
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        self?.toast.expire(ticket)
      }
    }
  }
  private(set) var global = false
  @ObservationIgnored private var permissionWatch: Task<Void, Never>?
  @ObservationIgnored var revealConsole: (() -> Void)?
  var phase: Phase?
  var demo = false
  var scope = Scope.CODE
  var asrTime = [SpeechService: Int]()
  var llmTime = [String: Int]()
  var terms = [Term]()
  var progression = VoiceProgression()
  var latest: Record?
  var isTrial = false
  var deletingTerm = false
  var learned: Term?
  var database: MemoryStore?
  var revision = 0
  var recordVersion = 0
  var ready = false
  var indexes = [Scope: SceneIndex]()
  var styles = StyleProfile.defaults
  let harvester = ContextHarvester()
  let models = Dictionary(
    uniqueKeysWithValues: OfflineModelID.allCases.map { ($0, OfflineModelManager(id: $0)) })
  let archive = AudioArchiveStore()
  let playback = PlaybackQueue()
  var usage = ArchiveUsage()
  var configured = Set<String>()
  var credentialRevision = 0
  var ollamaModels = Set<String>()
  let sound = TactileSoundPlayer()
  var modelStates = [OfflineModelID: ModelState]()
  var installed = [OfflineModelID: ModelMeta]()
  var managing = Set<OfflineModelID>()
  var localMode: LocalMode?
  var localMessage = ""
  var recording = false
  var listener: Task<Void, Never>?
  let capture = AudioCaptureEngine(), keys = KeychainStore(), monitor = HotkeyMonitor(),
    ducker = SystemAudioDucker()
  var panel: FloatingHUDPanel?
  private var start = Date()
  private var held = false
  private var busy = false
  private var cutoff: Task<Void, Never>?
  init() {
    prefs = Preferences()
    if let data = UserDefaults.standard.data(forKey: "preferences") {
      do { prefs = try JSONDecoder().decode(Preferences.self, from: data) } catch {
        notice = "配置读取失败，使用默认设置"
      }
    }
    load()
    for id in OfflineModelID.allCases { manage(.restore, id) }
  }
  var palette: Palette { Palette(prefs) }
  var preview: Bool { demo || phase == nil }
  var idle: Bool { !busy && ready && !deletingTerm }
  func stopPermissionWatch() {
    permissionWatch?.cancel()
    permissionWatch = nil
  }
  func install() {
    global = monitor.install(key: prefs.key, flags: .init(rawValue: prefs.flags)) {
      [weak self] down in
      guard let self else { return }
      if down { begin(inject: true) } else if held { stop() }
    }
    if global {
      stopPermissionWatch()
    } else if permissionWatch == nil {
      permissionWatch = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
          guard let self, !Task.isCancelled, !self.global else { return }
          // Reinstalling the monitor releases its hold gate. Never interrupt an active trial.
          if !self.held && AXIsProcessTrusted() { self.install() }
        }
      }
    }
  }

  private func showConsole() {
    revealConsole?()
    NSApp.activate(ignoringOtherApps: true)
  }

  func provider(_ type: SpeechService, words: [String] = []) throws -> any ASRProvider {
    if type == .seed {
      return try VolcSeedASRClient(read: keys.read, hotwords: words)
    }
    guard let key = try keys.read("ali") else { throw SpeechError.credentials }
    return AliyunFunASRClient(
      key: key, workspace: prefs.workspace, vocabulary: prefs.vocabulary,
      hotwords: words, qwen: type == .qwen)
  }
  func probe(_ type: SpeechService) {
    Task {
      do {
        let engine = try provider(type)
        asrTime[type] = try await engine.probe()
        notice = "已连接 · 静音探测"
      } catch {
        asrTime[type] = nil
        notice = error.localizedDescription
      }
    }
  }
  func show(_ next: Phase) {
    if prefs.sounds != false && phase != next {
      switch next {
      case .wake: sound.play(.wake)
      case .offline: sound.play(.offlineOrError)
      case .injected: sound.play(.injected)
      default: break
      }
    }
    phase = next
    if panel == nil { panel = FloatingHUDPanel(self) }
    panel?.displayIsland()
  }
  func close() {
    panel?.orderOut(nil)
    phase = nil
    demo = false
    isTrial = false
    busy = false
    recording = false
    localMode = nil
    localMessage = ""
    held = false
  }
  func simulate(offline: Bool = false) {
    guard idle else { return }
    listener?.cancel()
    learned = nil
    panel?.orderOut(nil)
    busy = true
    demo = true
    scope = .CODE
    notice = ""
    Task {
      show(.wake)
      try? await Task.sleep(for: .milliseconds(420))
      if offline { localMessage = "演示 · " + offlineProvider.preferred.rawValue }
      show(offline ? .offline : .listening)
      try? await Task.sleep(for: .milliseconds(1700))
      if offline {
        close()
        return
      }
      show(.polishing)
      try? await Task.sleep(for: .milliseconds(1100))
      show(.injected)
      try? await Task.sleep(for: .milliseconds(750))
      close()
    }
  }
  func restorePlayback(wait: Bool = false) {
    playback.end(wait: wait)
    ducker.restore()
  }
  func stop() {
    held = false
    cutoff?.cancel()
    if recording {
      recording = false
      capture.stop()
      restorePlayback()
      if localMode == nil { show(.polishing) }
    }
  }
  func begin(inject: Bool) {
    guard idle else { return }
    listener?.cancel()
    learned = nil
    panel?.orderOut(nil)
    let app = NSWorkspace.shared.frontmostApplication
    let frontID = app?.bundleIdentifier ?? ""
    let inConsole =
      inject && frontID == Bundle.main.bundleIdentifier && app?.processIdentifier == getpid()
    let privacyNotice = "当前应用或密码框已受隐私保护，禁止听写上屏"
    if inConsole && (Privacy.blocked(frontID, deny: deny) || TextInjector.protectedLocalFocus) {
      notice = privacyNotice
      return
    }
    let copyTrial = inConsole && !TextInjector.hasEditableFocusInCurrentApp()
    let injector: TextInjector?
    if inject && !copyTrial {
      guard AXIsProcessTrusted() else {
        notice = "未获辅助功能授权：请在系统设置中重新开关 Speakey 权限"
        if global { install() }
        showConsole()
        return
      }
      guard let target = TextInjector(deny: deny), target.pid == app?.processIdentifier else {
        notice = privacyNotice
        if !inConsole { showConsole() }
        return
      }
      injector = target
    } else {
      injector = nil
    }
    let bundle = injector == nil ? "" : frontID
    scope = injector == nil ? .CODE : ContextHarvester.scope(bundle, app?.localizedName ?? "")
    guard let index = indexes[scope], let database else { return }
    let words = index.hot.build(harvester.snapshot(bundle)?.keywords ?? [])
    busy = true
    held = inject
    isTrial = injector == nil
    let appName = isTrial ? "Speakey" : app?.localizedName ?? ""
    notice = ""
    Task {
      defer {
        capture.stop()
        restorePlayback()
        cutoff?.cancel()
        close()
      }
      do {
        let automatic = prefs.automatic
        let local = offlineProvider
        let engine: ASRRouter
        do {
          let primary = try provider(prefs.service, words: words)
          engine = ASRRouter(primary, automatic: automatic, local: local) {
            await self.setLocal(local.preferred)
          }
        } catch SpeechError.credentials where automatic {
          engine = ASRRouter(local, automatic: false)
        }
        guard
          AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        else { throw SpeechError.denied }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw SpeechError.denied }
        guard held || !inject else { return }
        show(.wake)
        start = Date()
        let stream = try capture.start()
        recording = true
        let retain = prefs.keepRecordings != false
        if prefs.pauseMusic != false {
          playback.begin { [ducker] in ducker.lower() }
        } else if prefs.duck {
          ducker.lower()
        }
        cutoff = Task {
          try? await Task.sleep(for: .milliseconds(320))
          if !Task.isCancelled && phase == .wake { show(.listening) }
          try? await Task.sleep(for: .milliseconds(89680))
          if !Task.isCancelled { stop() }
        }
        let (raw, pcm) = try await engine.recognize(stream, retainPCM: retain)
        stop()
        let seconds = -start.timeIntervalSinceNow
        let pass = index.pass.apply(raw)
        var result = pass.text
        do {
          if localMode == nil {
            result = try await polish(
              pass, scope, reference: harvester.snapshot(bundle), words: words)
          }
        } catch { notice = "润色失败，已保留本机纠偏结果" }
        var record = Record(raw, result, scope, seconds: seconds)
        record.pass1 = pass.text
        record.bundleID = bundle
        record.appName = appName
        record.fixes = pass.fixes
        record.latencyMS = Int(-start.timeIntervalSinceNow * 1000)
        try await database.commitRecord(record, hits: pass.hits)
        if let pcm, prefs.keepRecordings != false {
          let recordID = record.id
          Task {
            do {
              try await archive.save(pcm, id: recordID)
              usage = try await archive.usage()
            } catch { notice = "文字已保存，录音缓存写入或统计失败" }
          }
        }
        latest = record
        recordVersion += 1
        Task { await refreshProgression() }
        if !pass.hits.isEmpty {
          Task {
            do { try await refreshTerms(database) } catch { notice = error.localizedDescription }
          }
        }
        if let injector {
          guard !Privacy.blocked(bundle, deny: deny) else { throw CocoaError(.userCancelled) }
          try await injector.insert(result)
          listen(injector, result, scene: scope)
        } else if copyTrial {
          let board = NSPasteboard.general
          board.clearContents()
          notice =
            board.setString(result, forType: .string)
            ? "试说结果已复制，切到任意输入框按住热键即可直接上屏"
            : "复制失败，试说结果已保存在语音记录"
        }
        show(.injected)
        try? await Task.sleep(for: .milliseconds(750))
      } catch {
        capture.stop()
        restorePlayback()
        cutoff?.cancel()
        notice = error.localizedDescription
        if prefs.sounds != false && phase != .offline && localMode == nil {
          sound.play(.offlineOrError)
        }
        if localMode != nil {
          localMessage = error.localizedDescription
          show(.offline)
          try? await Task.sleep(for: .seconds(2))
        } else if inject {
          showConsole()
        }
      }
    }
  }
}
