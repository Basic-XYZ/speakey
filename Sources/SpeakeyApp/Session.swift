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
enum SpeechService: String, Codable, CaseIterable {
  case seed = "Seed-ASR 2.0"
  case fun = "Fun-ASR"
  case qwen = "Qwen-ASR"
}
struct Preferences: Codable {
  var excluded: String?
  var clipboard: Bool?
  var sounds: Bool?
  var mirror: String?
  var adapterPath: String?
  var light = false, service = SpeechService.seed, workspace = "",
    vocabulary = "", automatic = true
  var main = "", backup = "", models = LLMProviderConfig.presets, threshold = 25, duck = false
  var key: UInt16 = 61, flags: UInt = 0, keyName = "右 ⌥"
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
  var global = false
  var phase: Phase?
  var demo = false
  var scope = Scope.CODE
  var asrTime = [SpeechService: Int]()
  var llmTime = [String: Int]()
  var terms = [Term]()
  var history = [Record]()
  var statistics = Statistics([])
  var learned: Term?
  var database: MemoryStore?
  var revision = 0
  var recordVersion = 0
  var ready = false
  var indexes = [Scope: SceneIndex]()
  var styles = StyleProfile.defaults
  let harvester = ContextHarvester()
  let models = OfflineModelManager()
  let sound = TactileSoundPlayer()
  var modelState = ModelState.absent
  var model: ModelMeta?
  var managing = false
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
  var sample = Record("嗯，给思微夫特加一个深色模式", "给 SwiftUI 加一个深色模式。", .CODE)
  init() {
    prefs = Preferences()
    if let data = UserDefaults.standard.data(forKey: "preferences") {
      do { prefs = try JSONDecoder().decode(Preferences.self, from: data) } catch {
        notice = "配置读取失败，使用默认设置"
      }
    }
    load()
    manage(.restore)
  }
  var palette: Palette { Palette(prefs) }
  var preview: Bool { demo || phase == nil }
  var idle: Bool { !busy && ready }
  func install() {
    global = monitor.install(key: prefs.key, flags: .init(rawValue: prefs.flags)) {
      [weak self] down in
      guard let self else { return }
      if down { begin(inject: true) } else if held { stop() }
    }
  }
  func provider(_ type: SpeechService, words: [String] = []) throws -> any ASRProvider {
    if type == .seed {
      guard let app = try keys.read("seed.id"), let token = try keys.read("seed.token") else {
        throw SpeechError.credentials
      }
      return VolcSeedASRClient(
        appID: app, token: token,
        hotwords: words)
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
      sample = Examples.records[0]
      show(.injected)
      try? await Task.sleep(for: .milliseconds(750))
      if !terms.contains(where: { $0.word == "SwiftUI" }),
        let term = Term("思微夫特 -> SwiftUI", .CODE, pending: true)
      {
        learned = term
        try? await Task.sleep(for: .milliseconds(2500))
        learned = nil
      }
      close()
    }
  }
  func stop() {
    held = false
    cutoff?.cancel()
    if recording {
      recording = false
      capture.stop()
      ducker.restore()
      if localMode == nil { show(.polishing) }
    }
  }
  func begin(inject: Bool) {
    guard idle else { return }
    listener?.cancel()
    learned = nil
    panel?.orderOut(nil)
    let injector = inject ? TextInjector(deny: deny) : nil
    guard !inject || injector != nil else {
      notice = "请授权辅助功能并聚焦可编辑文本"
      return
    }
    let app = NSWorkspace.shared.frontmostApplication
    let bundle = inject ? app?.bundleIdentifier ?? "" : ""
    scope = inject ? ContextHarvester.scope(bundle, app?.localizedName ?? "") : .CODE
    guard let index = indexes[scope], let database else { return }
    let words = index.hot.build(harvester.snapshot(bundle)?.keywords ?? [])
    busy = true
    held = inject
    notice = ""
    Task {
      defer {
        capture.stop()
        ducker.restore()
        cutoff?.cancel()
        close()
      }
      do {
        let automatic = prefs.automatic
        let local = offlineProvider
        let engine: any ASRProvider
        do {
          let primary = try provider(prefs.service, words: words)
          engine = ASRRouter(primary, automatic: automatic, local: local) {
            await self.setLocal(local.preferred)
          }
        } catch SpeechError.credentials where automatic {
          engine = local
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
        if prefs.duck { ducker.lower() }
        cutoff = Task {
          try? await Task.sleep(for: .milliseconds(320))
          if !Task.isCancelled && phase == .wake { show(.listening) }
          try? await Task.sleep(for: .milliseconds(89680))
          if !Task.isCancelled { stop() }
        }
        let raw = try await engine.transcribe(stream)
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
        sample = Record(raw, result, scope, seconds: seconds)
        sample.pass1 = pass.text
        sample.bundleID = bundle
        sample.fixes = pass.fixes
        sample.latencyMS = Int(-start.timeIntervalSinceNow * 1000)
        try await database.commitRecord(sample, hits: pass.hits)
        history.insert(sample, at: 0)
        recordVersion += 1
        statistics = try await database.statistics()
        if history.count > 100 { history.removeLast() }
        if !pass.hits.isEmpty {
          Task {
            do { try await refreshTerms(database) } catch { notice = error.localizedDescription }
          }
        }
        if let injector {
          guard !Privacy.blocked(bundle, deny: deny) else { throw CocoaError(.userCancelled) }
          try await injector.insert(result)
          listen(injector, result, scene: scope)
        }
        show(.injected)
        try? await Task.sleep(for: .milliseconds(750))
      } catch {
        capture.stop()
        ducker.restore()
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
          NSApp.activate(ignoringOtherApps: true)
          NSApp.windows.first { !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
        }
      }
    }
  }
}
enum Examples {
  static let records = [
    Record("嗯，给思微夫特加一个深色模式", "给 SwiftUI 加一个深色模式。", .CODE), Record("明天下午三点见", "明天下午三点见", .CHAT),
    Record("请更新一下诺申里的排期", "请更新 Notion 里的排期。", .DOCS), Record("先把这个合到慢分支", "先把这个合到 main 分支。", .CODE),
  ]
  static let words = [
    "Speakey", "思微夫特 -> SwiftUI", "Cursor", "飞书", "诺申 -> Notion", "CoreAudio", "WebSocket",
    "DashScope", "艾克斯扣的 -> Xcode", "Keychain", "AppKit", "豆包 Seed", "OpenAI", "Claude", "快语",
    "GitHub",
  ].enumerated().compactMap { i, name in
    Term(
      name,
      name == "飞书"
        ? .CHAT
        : name.contains("Notion") ? .DOCS : ["Speakey", "快语"].contains(name) ? .ALL : .CODE,
      hits: max(1, 86 - i * 6),
      created: Date().addingTimeInterval(Double(i - 20) * 3600), pending: i > 13)
  }
}
