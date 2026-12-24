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
  var light = false, accent = Accent.silver.rawValue, service = SpeechService.seed, workspace = "",
    vocabulary = "", automatic = true, download = false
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
  var notice = ""
  var global = false
  var phase: Phase?
  var demo = false
  var scope = Scope.CODE
  var asrTime = [SpeechService: Int]()
  var llmTime = [String: Int]()
  var terms = [Term]()
  var history = [Record]()
  var learned: Term?
  let capture = AudioCaptureEngine(), keys = KeychainStore(), monitor = HotkeyMonitor(),
    ducker = SystemAudioDucker()
  private var panel: FloatingHUDPanel?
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
  }
  var palette: Palette { Palette(prefs) }
  var preview: Bool { demo || phase == nil }
  var idle: Bool { !busy }
  func install() {
    global = monitor.install(key: prefs.key, flags: .init(rawValue: prefs.flags)) {
      [weak self] down in
      guard let self else { return }
      if down { begin(inject: true) } else if held { stop() }
    }
  }
  func provider(_ type: SpeechService, scope: Scope) throws -> any ASRProvider {
    let words = Order.hot.sorted(terms).filter { $0.scope == .ALL || $0.scope == scope }.map(\.word)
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
      qwen: type == .qwen)
  }
  func probe(_ type: SpeechService) {
    Task {
      do {
        let engine = try provider(type, scope: .ALL)
        asrTime[type] = try await engine.probe()
        notice = "已连接 · 静音探测"
      } catch {
        asrTime[type] = nil
        notice = error.localizedDescription
      }
    }
  }
  func polish(_ value: String, _ scene: Scope, force: Bool = false) async throws -> String {
    guard let primary = prefs.models.first(where: { $0.id == prefs.main }) else {
      if force { throw SpeechError.credentials }
      return value
    }
    return try await LLMCorrectionClient().correct(
      value, primary: primary, fallback: prefs.models.first { $0.id == prefs.backup },
      style: StyleProfile.defaults.first { $0.scope == scene }?.instruction ?? "",
      threshold: force ? 0 : prefs.threshold)
  }
  func show(_ next: Phase) {
    phase = next
    if panel == nil { panel = FloatingHUDPanel(self) }
    panel?.displayIsland()
  }
  func close() {
    panel?.orderOut(nil)
    phase = nil
    demo = false
    busy = false
    held = false
  }
  func simulate(offline: Bool = false) {
    guard idle else { return }
    busy = true
    demo = true
    scope = .CODE
    notice = ""
    Task {
      show(.wake)
      try? await Task.sleep(for: .milliseconds(420))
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
        terms.append(term)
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
    if phase == .listening || phase == .wake {
      capture.stop()
      ducker.restore()
      show(.polishing)
    }
  }
  func begin(inject: Bool) {
    guard idle else { return }
    let injector = inject ? TextInjector() : nil
    guard !inject || injector != nil else {
      notice = "请授权辅助功能并聚焦可编辑文本"
      return
    }
    let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
    scope =
      inject
      ? (["Cursor", "Xcode", "Code"].contains(app)
        ? .CODE : ["WeChat", "微信", "飞书", "Lark"].contains(app) ? .CHAT : .DOCS) : .CODE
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
        let engine = try provider(prefs.service, scope: scope)
        guard
          AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        else { throw SpeechError.denied }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw SpeechError.denied }
        guard held || !inject else { return }
        show(.wake)
        start = Date()
        let stream = try capture.start()
        if prefs.duck { ducker.lower() }
        cutoff = Task {
          try? await Task.sleep(for: .milliseconds(320))
          if !Task.isCancelled && phase == .wake { show(.listening) }
          try? await Task.sleep(for: .seconds(90))
          if !Task.isCancelled { stop() }
        }
        let raw = try await ASRRouter(engine, automatic: prefs.automatic).transcribe(stream)
        stop()
        let seconds = -start.timeIntervalSinceNow
        var local = raw
        for i in terms.indices
        where !terms[i].pending && (terms[i].scope == .ALL || terms[i].scope == scope) {
          let term = terms[i]
          if local.contains(term.source ?? term.word) {
            terms[i].hits += 1
            if let from = term.source {
              local = local.replacingOccurrences(of: from, with: term.word)
            }
          }
        }
        var result = local
        do { result = try await polish(local, scope) } catch { notice = "润色失败，已保留识别文本" }
        sample = Record(raw, result, scope, seconds: seconds)
        history.insert(sample, at: 0)
        try await injector?.insert(result)
        show(.injected)
        try? await Task.sleep(for: .milliseconds(750))
      } catch {
        capture.stop()
        ducker.restore()
        cutoff?.cancel()
        notice = error.localizedDescription
        if case SpeechError.offline = error {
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
