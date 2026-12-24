import AVFoundation
import SpeakeyCore
import SwiftUI
import os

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
      if prefs.workspace != oldValue.workspace || prefs.vocabulary != oldValue.vocabulary {
        asrTickets.invalidate()
        asrTime = [:]
      }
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
  private let log = Logger(subsystem: "app.speakey.mac", category: "Dictation")
  private(set) var hotkeyStatus = HotkeyStatus.unavailable
  var global: Bool { hotkeyStatus.connected }
  @ObservationIgnored private var wakeWatch: Task<Void, Never>?
  @ObservationIgnored private var permissionWatch: Task<Void, Never>?
  @ObservationIgnored var revealConsole: (() -> Void)?
  var phase: Phase?
  var demo = false
  var scope = Scope.CODE
  @ObservationIgnored var asrTickets = ProbeTickets<SpeechService>()
  @ObservationIgnored var llmTickets = ProbeTickets<String>()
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
  var repolishing = Set<UUID>()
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
  var recording = false {
    didSet { monitor.syncRecordingState(recording) }
  }
  var listener: Task<Void, Never>?
  let capture = AudioCaptureEngine(), keys = KeychainStore(), monitor = HotkeyMonitor(),
    ducker = SystemAudioDucker()
  var panel: FloatingHUDPanel?
  private var start = Date()
  private var captureSeconds: TimeInterval = 0
  private var held = false
  private var busy = false
  private var cutoff: Task<Void, Never>?
  private var dictationTask: Task<Void, Never>?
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
    wakeWatch?.cancel()
    permissionWatch = nil
    wakeWatch = nil
    monitor.stop()
  }

  func install() {
    _ = monitor.install(
      key: prefs.key, flags: .init(rawValue: prefs.flags),
      mode: prefs.effectiveTriggerMode,
      feedback: { [weak self] in self?.hotkeyStatus = $0 }
    ) { [weak self] event in
      guard let self else { return }
      switch event {
      case .start:
        begin(inject: true)
      case .stop:
        if held { stop() }
      case .toggle:
        if recording {
          stop()
        } else if idle {
          begin(inject: true)
        }
      case .cancel:
        if busy { cancelDictation() }
      }
    }
    hotkeyStatus = monitor.status
    guard permissionWatch == nil else { return }
    permissionWatch = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
        guard let self else { return }
        monitor.refresh()
      }
    }
    wakeWatch = Task { [weak self] in
      for await _ in NSWorkspace.shared.notificationCenter.notifications(
        named: NSWorkspace.didWakeNotification)
      {
        guard let self, !Task.isCancelled else { return }
        install()
      }
    }
  }

  private func refused(_ reason: String, reveal: Bool = true) {
    log.notice("begin refused ready=\(self.ready) busy=\(self.busy) deleting=\(self.deletingTerm)")
    notice = reason
    if reveal { showConsole() }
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
    let ticket = asrTickets.begin(type)
    Task {
      do {
        let engine = try provider(type)
        let time = try await engine.probe()
        guard asrTickets.isCurrent(ticket, for: type) else { return }
        asrTime[type] = time
        notice = "已连接 · 静音探测"
      } catch {
        guard asrTickets.isCurrent(ticket, for: type) else { return }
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
    log.info("phase=\(next.rawValue, privacy: .public)")
    phase = next
    if panel == nil { panel = FloatingHUDPanel(self) }
    panel?.displayIsland(interactive: learned != nil)
  }
  func close() {
    panel?.hideIsland()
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
    panel?.hideIsland()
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
    ducker.restore()
    playback.end(wait: wait)
  }
  func stop() {
    held = false
    cutoff?.cancel()
    if recording {
      recording = false
      captureSeconds = max(0, -start.timeIntervalSinceNow)
      capture.stop()
      restorePlayback()
      if localMode == nil { show(.polishing) }
    }
  }
  func cancelDictation() {
    log.info("cancelled")
    held = false
    recording = false
    cutoff?.cancel()
    dictationTask?.cancel()
    dictationTask = nil
    capture.stop()
    restorePlayback()
    close()
    notice = "已取消本次听写"
  }
  func begin(inject: Bool) {
    log.info("begin inject=\(inject)")
    guard idle else {
      refused(!ready ? "记忆库未就绪，请检查本机存储后重试" : "正在处理上一项操作，请稍后再试", reveal: !busy)
      return
    }
    if inject && HotkeyMonitor.secureInput {
      refused("安全输入已开启，暂停听写")
      return
    }
    listener?.cancel()
    learned = nil
    panel?.hideIsland()
    let app = NSWorkspace.shared.frontmostApplication
    let frontID = app?.bundleIdentifier ?? ""
    let inConsole =
      inject && frontID == Bundle.main.bundleIdentifier && app?.processIdentifier == getpid()
    let privacyNotice = "当前应用或密码框已受隐私保护，禁止听写上屏"
    if inConsole && (Privacy.blocked(frontID, deny: deny) || TextInjector.protectedLocalFocus) {
      refused(privacyNotice, reveal: false)
      return
    }
    let copyTrial = inConsole && !TextInjector.hasEditableFocusInCurrentApp()
    let injector: TextInjector?
    if inject && !copyTrial {
      guard AXIsProcessTrusted() else {
        notice = "请授权辅助功能。若已勾选仍无效，请选中 Speakey 点左下角「-」移除后再点「+」重新添加"
        monitor.refresh()
        showConsole()
        return
      }
      guard let target = TextInjector(deny: deny), target.pid == app?.processIdentifier else {
        refused(privacyNotice, reveal: !inConsole)
        return
      }
      injector = target
    } else {
      injector = nil
    }
    let bundle = injector == nil ? "" : frontID
    scope = injector == nil ? .CODE : ContextHarvester.scope(bundle, app?.localizedName ?? "")
    guard let index = indexes[scope], let database else {
      refused("记忆库或词库索引未就绪，请稍后重试")
      return
    }
    let words = index.hot.build(harvester.snapshot(bundle)?.keywords ?? [])
    busy = true
    held = inject
    isTrial = injector == nil
    let appName = isTrial ? "Speakey" : app?.localizedName ?? ""
    let isToggle = prefs.effectiveTriggerMode == .toggle
    notice = ""
    dictationTask = Task {
      defer {
        dictationTask = nil
        capture.stop()
        restorePlayback()
        cutoff?.cancel()
        close()
      }
      do {
        let permission = AVCaptureDevice.authorizationStatus(for: .audio)
        log.info("mic status=\(permission.rawValue)")
        if permission == .notDetermined {
          notice = isToggle ? "首次听写需要麦克风权限，允许后再按一下热键" : "首次听写需要麦克风权限，允许后再按住热键"
          if inject { showConsole() }
          guard await AVCaptureDevice.requestAccess(for: .audio) else { throw SpeechError.denied }

        } else if permission != .authorized {
          throw SpeechError.denied
        }
        switch MicrophoneStart.afterAuthorization(
          requested: permission == .notDetermined, inject: inject, held: held)
        {
        case .start: break
        case .retry:
          notice = isToggle ? "已获麦克风权限，请回到输入框再按一下热键" : "已获麦克风权限，请回到输入框再按住热键"
          return
        case .released:
          refused("热键已松开，请按住直到出现气泡")
          return
        }
        show(.wake)
        if prefs.polishing, let primary = prefs.models.first(where: { $0.id == prefs.main }) {
          LLMCorrectionClient(store: keys).prewarm(primary)
        }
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
        start = Date()
        let stream = try capture.start()
        log.info("capture started")
        recording = true
        let retain = prefs.keepRecordings != false
        if prefs.pauseMusic != false {
          ducker.lower()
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
        let seconds = captureSeconds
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
          let outcome = try await injector.insert(result)
          if outcome == .copiedFallback {
            notice = "已切离原输入框，内容已存入剪贴板（⌘V 粘贴）"
          } else {
            listen(injector, result, scene: scope)
          }
        } else if copyTrial {
          let board = NSPasteboard.general
          board.clearContents()
          let hint = isToggle ? "按一下热键开始，再按一下即可直接上屏" : "按住热键即可直接上屏"
          notice =
            board.setString(result, forType: .string)
            ? "试说结果已复制，切到任意输入框" + hint
            : "复制失败，试说结果已保存在语音记录"
        }
        show(.injected)
        try? await Task.sleep(for: .milliseconds(750))
      } catch is CancellationError {
        capture.stop()
        restorePlayback()
        cutoff?.cancel()
      } catch {
        capture.stop()
        restorePlayback()
        cutoff?.cancel()
        log.error(
          "failed type=\(String(describing: type(of: error)), privacy: .public) code=\((error as NSError).code) msg=\(error.localizedDescription, privacy: .public)"
        )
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
