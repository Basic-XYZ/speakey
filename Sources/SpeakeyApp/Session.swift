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
  var pendingAudioRecords = [Record]()
  var isTrial = false
  var deletingTerm = false
  var learned: Term?
  var database: MemoryStore?
  var revision = 0
  var recordVersion = 0
  var repolishing = Set<UUID>()
  var retranscribing = Set<UUID>()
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
  /// Live streaming caption displayed inside the floating capsule (never injected directly into target input while speaking).
  var liveCaption = ""
  @ObservationIgnored private var liveCaptionTarget = ""
  @ObservationIgnored private var captionPacerTask: Task<Void, Never>?
  var recording = false {
    didSet { monitor.syncRecordingState(recording) }
  }
  var listener: Task<Void, Never>?
  let capture = AudioCaptureEngine(), keys = KeychainStore(), monitor = HotkeyMonitor(),
    ducker = SystemAudioDucker(), updater = UpdateService()
  var panel: FloatingHUDPanel?
  var updateState = UpdateState.idle
  @ObservationIgnored var updateTask: Task<Void, Never>?
  @ObservationIgnored var updateScheduleTask: Task<Void, Never>?

  private enum StopDeliveryMode {
    case inject(TextInjector)
    case copyToClipboard(hint: String)
    case blockedPrivacy(hint: String)
    case inAppTrialNoCopy
  }

  private struct StopDestination {
    let delivery: StopDeliveryMode
    let scope: Scope
    let bundleID: String
    let appName: String
    let index: SceneIndex
    let primarySnapshot: ContextSnapshot?
    let visitedSnapshots: [ContextSnapshot]
    let words: [String]
  }

  private var activeSessionToken: UInt64 = 0
  private var activeVault: StreamingAudioVault?
  private var activeDraftTracker: LiveDraftTracker?
  private var activeSpecPolisher: DualSlotSpeculativePolisher?
  private var activeSpecLaunch: (@Sendable (String) async -> DualSlotSpeculativePolisher.Outcome?)?
  private var activeInjectRequested = false
  private var visitedBundleIDs: [String] = []
  private var appSwitchWatch: Task<Void, Never>?
  private var lockedStopDestination: StopDestination?
  private var initialRecentOutputs: (bundleID: String, items: [String]) = ("", [])
  private var start = Date()
  private var captureSeconds: TimeInterval = 0
  private var held = false
  private var busy = false
  private var cutoff: Task<Void, Never>?
  private var stopGraceTask: Task<Void, Never>?
  private var keepAliveTask: Task<Void, Never>?
  private var badgeHideTask: Task<Void, Never>?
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
    startAutoUpdateSchedulerIfNeeded()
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

  /// Safely seals any active crash-safe audio vault and releases audio hardware on app termination.
  func shutdownSafely() {
    activeSessionToken &+= 1
    appSwitchWatch?.cancel()
    appSwitchWatch = nil
    cutoff?.cancel()
    stopGraceTask?.cancel()
    keepAliveTask?.cancel()
    badgeHideTask?.cancel()
    dictationTask?.cancel()
    updateTask?.cancel()
    updateScheduleTask?.cancel()
    capture.stop()
    _ = activeVault?.finalize(discard: false)
    activeVault = nil
    stopPermissionWatch()
    restorePlayback(wait: true)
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
        if busy { cancelDictation() } else { dismissBadge() }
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
        VolcSeedASRClient.prewarmStandby()
      }
    }
  }

  private func refused(_ reason: String, reveal: Bool = false) {
    log.notice("begin refused ready=\(self.ready) busy=\(self.busy) deleting=\(self.deletingTerm)")
    notice = reason
    if reveal { showConsole() }
  }

  private func showConsole() {
    revealConsole?()
    NSApp.activate(ignoringOtherApps: true)
  }

  func provider(
    _ type: SpeechService, words: [String] = [], dialogContext: [String] = [],
    onPartial: (@Sendable (String, Bool) -> Void)? = nil
  ) throws -> any ASRProvider {
    if type == .seed {
      return try VolcSeedASRClient(
        read: keys.read, hotwords: words, dialogContext: dialogContext,
        enableNonstream: true, onPartial: onPartial)
    }
    guard let key = try keys.read("ali") else { throw SpeechError.credentials }
    return AliyunFunASRClient(
      key: key, workspace: prefs.workspace, vocabulary: prefs.vocabulary,
      hotwords: words, qwen: type == .qwen, onPartial: onPartial)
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
    panel?.displayIsland(interactive: learned != nil || canDismissOfflineBadge)
  }

  var canDismissOfflineBadge: Bool { !busy && phase == .offline && learned == nil }

  func dismissBadge() {
    guard !busy, learned == nil, phase == .offline || phase == .injected else { return }
    close()
  }

  private func finishWithBadge(_ phase: Phase, message: String, token: UInt64) {
    close(hidePanel: false)
    localMessage = message
    show(phase)
    badgeHideTask = Task { [weak self] in
      do { try await Task.sleep(for: phase == .offline ? .seconds(2) : .milliseconds(650)) }
      catch { return }
      guard let self, !Task.isCancelled, self.activeSessionToken == token else { return }
      self.dismissBadge()
    }
  }

  func close(hidePanel: Bool = true) {
    badgeHideTask?.cancel()
    badgeHideTask = nil
    resetLiveCaption()
    if hidePanel { panel?.hideIsland() }
    phase = nil
    demo = false
    isTrial = false
    busy = false
    recording = false
    localMode = nil
    localMessage = ""
    held = false
    activeDraftTracker = nil
    activeSpecPolisher?.cancelAll()
    activeSpecPolisher = nil
    activeSpecLaunch = nil
  }

  func resetLiveCaption() {
    captionPacerTask?.cancel()
    captionPacerTask = nil
    liveCaptionTarget = ""
    if !liveCaption.isEmpty { liveCaption = "" }
  }

  /// Smooth Doubao-style single-line caption pacer: glides out newly recognized characters
  /// at ~18ms/char (catching up faster on bursts) and snaps near-tail two-pass revisions cleanly.
  func pushLiveCaption(_ raw: String) {
    let singleLine = raw
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !singleLine.isEmpty else { return }
    liveCaptionTarget = singleLine

    // If two-pass revised earlier characters, immediately sync up to common prefix + 1 char.
    if !singleLine.hasPrefix(liveCaption) {
      let cur = Array(liveCaption)
      let tgt = Array(singleLine)
      var common = 0
      let lim = min(cur.count, tgt.count)
      while common < lim && cur[common] == tgt[common] { common += 1 }
      let snapLen = min(tgt.count, max(common + 1, cur.count))
      liveCaption = String(tgt.prefix(snapLen))
    } else if liveCaption.isEmpty {
      liveCaption = String(singleLine.prefix(1))
    }

    guard captionPacerTask == nil else { return }
    captionPacerTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let curCount = self.liveCaption.count
        let tgt = self.liveCaptionTarget
        let tgtCount = tgt.count
        guard tgtCount > curCount, tgt.hasPrefix(self.liveCaption) else {
          if tgt != self.liveCaption && !tgt.isEmpty {
            self.liveCaption = tgt
          }
          self.captionPacerTask = nil
          return
        }
        let backlog = tgtCount - curCount
        let delayMs = backlog >= 8 ? 10 : (backlog >= 4 ? 14 : 20)
        do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
        guard !Task.isCancelled else { return }
        let latestTarget = self.liveCaptionTarget
        if !latestTarget.hasPrefix(self.liveCaption) {
          self.liveCaption = latestTarget
          self.captionPacerTask = nil
          return
        }
        let rem = latestTarget.count - self.liveCaption.count
        guard rem > 0 else {
          self.captionPacerTask = nil
          return
        }
        let step = rem >= 8 ? 2 : 1
        let nextEnd = latestTarget.index(
          latestTarget.startIndex, offsetBy: self.liveCaption.count + min(step, rem))
        self.liveCaption = String(latestTarget[..<nextEnd])
      }
    }
  }

  func simulate(offline: Bool = false) {
    guard idle else { return }
    listener?.cancel()
    badgeHideTask?.cancel()
    resetLiveCaption()
    learned = nil
    panel?.hideIsland()
    activeSessionToken &+= 1
    let token = activeSessionToken
    busy = true
    demo = true
    scope = .CODE
    notice = ""
    dictationTask = Task {
      defer {
        if activeSessionToken == token {
          dictationTask = nil
          close()
        }
      }
      show(.wake)
      try? await Task.sleep(for: .milliseconds(360))
      guard !Task.isCancelled else { return }
      if offline { localMessage = "演示 · " + offlineProvider().preferred.rawValue }
      show(offline ? .offline : .listening)
      if offline {
        try? await Task.sleep(for: .milliseconds(1700))
        return
      }
      let demoChunks = [
        "保留现在的",
        "保留现在的胶囊，",
        "保留现在的胶囊，像豆包这样",
        "保留现在的胶囊，像豆包这样在气泡里实时出字",
      ]
      for chunk in demoChunks {
        try? await Task.sleep(for: .milliseconds(420))
        guard !Task.isCancelled else { return }
        pushLiveCaption(chunk)
      }
      try? await Task.sleep(for: .milliseconds(360))
      guard !Task.isCancelled else { return }
      show(.polishing)
      try? await Task.sleep(for: .milliseconds(900))
      guard !Task.isCancelled else { return }
      resetLiveCaption()
      show(.injected)
      try? await Task.sleep(for: .milliseconds(750))
    }
  }

  func restorePlayback(wait: Bool = false) {
    ducker.restore()
    playback.end(wait: wait)
  }

  /// Locks the target window, input focus, scene (`CODE`/`CHAT`/`DOCS`), and multi-window visited
  /// screen context at the exact instant the user presses Stop (`t = stop`), NOT when recording began.
  /// This lets users freely switch across multiple windows while speaking and paste straight into
  /// whichever input box they focus when finishing, while still guarding the ~0.4s `[stop -> insert]`
  /// polish window against unexpected popup focus theft.
  private func lockStopDestinationIfNeeded() -> StopDestination {
    if let existing = lockedStopDestination { return existing }
    appSwitchWatch?.cancel()
    appSwitchWatch = nil

    if !activeInjectRequested {
      let idx = indexes[.CODE] ?? SceneIndex(terms, .CODE)
      let dest = StopDestination(
        delivery: .inAppTrialNoCopy, scope: .CODE, bundleID: "", appName: "Speakey",
        index: idx, primarySnapshot: nil, visitedSnapshots: [], words: idx.hot.build([]))
      lockedStopDestination = dest
      return dest
    }

    let isToggle = prefs.effectiveTriggerMode == .toggle
    let stopApp = NSWorkspace.shared.frontmostApplication
    let stopID = stopApp?.bundleIdentifier ?? ""
    let stopName = stopApp?.localizedName ?? ""
    let inConsole =
      stopID == Bundle.main.bundleIdentifier && stopApp?.processIdentifier == getpid()
    let destScope: Scope = inConsole ? .CODE : ContextHarvester.scope(stopID, stopName)
    scope = destScope
    let destIndex = indexes[destScope] ?? SceneIndex(terms, destScope)

    let primarySnap =
      (!inConsole && !stopID.isEmpty && !Privacy.blocked(stopID, deny: deny))
      ? harvester.snapshot(stopID) : nil
    let visitedIDs = Array(visitedBundleIDs.filter { $0 != stopID }.reversed())
    let visitedSnaps = harvester.snapshots(for: visitedIDs)
    let mergedKeywords = Array(((primarySnap?.keywords ?? []) + visitedSnaps.flatMap(\.keywords)).prefix(100))
    let mergedWords = destIndex.hot.build(mergedKeywords)

    let delivery: StopDeliveryMode
    let recordedBundle: String
    let recordedAppName: String

    if inConsole {
      recordedBundle = ""
      recordedAppName = "Speakey"
      if TextInjector.protectedLocalFocus {
        delivery = .blockedPrivacy(hint: "当前应用或密码框已受隐私保护，已停止自动上屏")
      } else if TextInjector.hasEditableFocusInCurrentApp(),
        let target = TextInjector(deny: deny), target.pid == getpid()
      {
        delivery = .inject(target)
      } else {
        let hint = isToggle ? "按一下热键开始，再按一下即可直接上屏" : "按住热键即可直接上屏"
        delivery = .copyToClipboard(hint: "试说结果已复制，切到任意输入框" + hint)
      }
    } else if Privacy.blocked(stopID, deny: deny) || TextInjector.isCurrentFocusPasswordField {
      recordedBundle = ""
      recordedAppName = "隐私保护"
      delivery = .blockedPrivacy(hint: "当前应用或密码框已受隐私保护，已停止自动上屏")
    } else if TextInjector.isDesktopFileViewWithoutTextFocus(stopID) {
      recordedBundle = stopID
      recordedAppName = stopName.isEmpty ? "访达" : stopName
      delivery = .copyToClipboard(hint: "当前未聚焦输入框，内容已存入剪贴板（⌘V 粘贴）")
    } else if let target = TextInjector(deny: deny), target.pid == stopApp?.processIdentifier {
      recordedBundle = stopID
      recordedAppName = stopName
      delivery = .inject(target)
    } else {
      recordedBundle = stopID
      recordedAppName = stopName
      delivery = .copyToClipboard(hint: "当前未聚焦可写窗口，内容已存入剪贴板（⌘V 粘贴）")
    }

    let dest = StopDestination(
      delivery: delivery, scope: destScope, bundleID: recordedBundle, appName: recordedAppName,
      index: destIndex, primarySnapshot: primarySnap, visitedSnapshots: visitedSnaps,
      words: mergedWords)
    lockedStopDestination = dest
    return dest
  }

  private func makeSpeculativePolishLauncher(for dest: StopDestination)
    -> (@Sendable (String) async -> DualSlotSpeculativePolisher.Outcome?)?
  {
    guard prefs.polishing, let primaryModel = prefs.models.first(where: { $0.id == prefs.main })
    else { return nil }
    let backupModel = prefs.models.first(where: { $0.id == prefs.backup })
    let customStyle = prefs.customPolishPrompt
    let threshold = prefs.threshold
    let styleProfile = styles.first { $0.scope == dest.scope }
    let keysCopy = keys
    let indexPass = dest.index.pass
    let wordsCopy = dest.words
    let primarySnap = dest.primarySnapshot
    let visitedSnaps = dest.visitedSnapshots
    let recentCopy =
      (!dest.bundleID.isEmpty && initialRecentOutputs.bundleID == dest.bundleID)
      ? initialRecentOutputs.items : []
    let sceneCopy = dest.scope
    let omitPeriod = styleProfile?.omitTrailingPeriod ?? (sceneCopy == .CHAT)

    return { draft in
      let pass = indexPass.apply(draft)
      if pass.bypass(threshold) { return nil }
      let started = Date()
      let req = CorrectionRequest(
        pass: pass, snapshot: primarySnap, style: styleProfile,
        words: wordsCopy, recentContext: recentCopy, visitedSnapshots: visitedSnaps)
      let compact = CorrectionRequest.isCompactSingleClause(pass.text)
      let sysPrompt = CorrectionRequest.doubaoSystemPrompt(customStyle, compact: compact)
      do {
        var out = try await LLMCorrectionClient(store: keysCopy).correct(
          req.xmlUserContent(), primary: primaryModel, fallback: backupModel,
          style: sysPrompt, threshold: 0)
        out = FaithfulnessGuard.checked(
          out, against: pass.text,
          preserveCode: styleProfile?.preserveCodeTokens ?? false,
          allowedIdentifiers: req.allowedIdentifiers)
        out = ChatPunctuationNormalizer.normalize(
          out, scope: sceneCopy, omitTrailingPeriod: omitPeriod)
        let ms = Int(-started.timeIntervalSinceNow * 1000)
        return DualSlotSpeculativePolisher.Outcome(text: out, elapsedMs: ms)
      } catch {
        return nil
      }
    }
  }

  /// Adaptive tail-capture grace (0ms after pause, 55ms after brief silence, 110ms mid-syllable)
  /// paired with `t = 0ms` Stop-Time Destination Lock & Non-Destructive Dual-Slot Speculative Polish!
  func stop() {
    held = false
    cutoff?.cancel()
    keepAliveTask?.cancel()
    keepAliveTask = nil
    guard recording else { return }
    recording = false
    captureSeconds = max(0, -start.timeIntervalSinceNow)

    let dest = lockStopDestinationIfNeeded()
    activeSpecLaunch = makeSpeculativePolishLauncher(for: dest)

    // Stage 1 (t = 0ms): Immediately fire Slot 1 speculative polish while ASR drains final packet!
    if localMode == nil, let polisher = activeSpecPolisher, let launch = activeSpecLaunch,
      let tracker = activeDraftTracker
    {
      let draft = tracker.fullDraft
      if !draft.isEmpty {
        polisher.setPrimary(draft: draft, launch: launch)
        log.info("speculative polish launched at t=0ms chars=\(draft.count)")
      }
      tracker.setUpdateObserver { [weak session = self, weak polisher] updated in
        Task { @MainActor in
          guard let session, session.activeSpecPolisher === polisher, polisher != nil else { return }
          session.pushLiveCaption(updated)
          polisher?.offerIntermediate(draft: updated, launch: launch)
        }
      }
    }

    let trailingSilence = capture.trailingSilenceSeconds
    let graceMs: Int = trailingSilence >= 0.24 ? 0 : (trailingSilence >= 0.13 ? 55 : 110)
    let token = activeSessionToken
    if graceMs == 0 {
      capture.stop()
    } else {
      stopGraceTask?.cancel()
      stopGraceTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(graceMs))
        guard let self, self.activeSessionToken == token else { return }
        self.capture.stop()
      }
    }
    restorePlayback()
    if localMode == nil { show(.polishing) }
  }

  func cancelDictation() {
    log.info("cancelled")
    activeSessionToken &+= 1
    held = false
    recording = false
    appSwitchWatch?.cancel()
    appSwitchWatch = nil
    lockedStopDestination = nil
    visitedBundleIDs.removeAll()
    cutoff?.cancel()
    stopGraceTask?.cancel()
    keepAliveTask?.cancel()
    keepAliveTask = nil
    dictationTask?.cancel()
    dictationTask = nil
    capture.stop()
    _ = activeVault?.finalize(discard: true)
    activeVault = nil
    restorePlayback()
    close()
    notice = "已取消本次听写"
  }

  func begin(inject: Bool) {
    log.info("begin inject=\(inject)")
    guard idle else {
      refused(!ready ? "记忆库未就绪，请检查本机存储后重试" : "正在处理上一项操作，请稍后再试", reveal: !ready)
      return
    }
    if inject && HotkeyMonitor.secureInput {
      refused("安全输入已开启，暂停听写")
      return
    }
    listener?.cancel()
    badgeHideTask?.cancel()
    badgeHideTask = nil
    resetLiveCaption()
    learned = nil
    panel?.hideIsland()
    let app = NSWorkspace.shared.frontmostApplication
    let frontID = app?.bundleIdentifier ?? ""
    let inConsole =
      frontID == Bundle.main.bundleIdentifier && app?.processIdentifier == getpid()
    let privacyNotice = "当前应用或密码框已受隐私保护，禁止听写上屏"
    if inject {
      guard AXIsProcessTrusted() else {
        notice = "请授权辅助功能。若已勾选仍无效，请选中 Speakey 点左下角「-」移除后再点「+」重新添加"
        monitor.refresh()
        showConsole()
        return
      }
      if TextInjector.isCurrentFocusPasswordField {
        refused(privacyNotice, reveal: false)
        return
      }
    }
    let initialBundle = (!inject || inConsole || Privacy.blocked(frontID, deny: deny)) ? "" : frontID
    scope = initialBundle.isEmpty ? .CODE : ContextHarvester.scope(initialBundle, app?.localizedName ?? "")
    guard let initialIndex = indexes[scope], let database else {
      refused("记忆库或词库索引未就绪，请稍后重试", reveal: true)
      return
    }
    let initialSnapshot = initialBundle.isEmpty ? nil : harvester.snapshot(initialBundle)
    let initialWords = initialIndex.hot.build(initialSnapshot?.keywords ?? [])
    activeSessionToken &+= 1
    let token = activeSessionToken
    activeInjectRequested = inject
    lockedStopDestination = nil
    visitedBundleIDs = initialBundle.isEmpty ? [] : [initialBundle]
    initialRecentOutputs = ("", [])
    busy = true
    held = inject
    isTrial = !inject
    let initialAppName = !inject || inConsole ? "Speakey" : (app?.localizedName ?? "")
    let isToggle = prefs.effectiveTriggerMode == .toggle
    notice = ""

    // Track every window visited while speaking so mid-speech reference glances enrich `<screen_context>`
    // and the capsule's scene badge updates dynamically.
    appSwitchWatch?.cancel()
    if inject {
      appSwitchWatch = Task { [weak self] in
        for await note in NSWorkspace.shared.notificationCenter.notifications(
          named: NSWorkspace.didActivateApplicationNotification)
        {
          guard let self, !Task.isCancelled, self.activeSessionToken == token, self.busy else {
            return
          }
          self.harvester.triggerRefresh()
          guard
            let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey]
              as? NSRunningApplication,
            let bid = activated.bundleIdentifier,
            !bid.isEmpty,
            bid != Bundle.main.bundleIdentifier,
            !Privacy.blocked(bid, deny: self.deny)
          else { continue }
          self.visitedBundleIDs.removeAll { $0 == bid }
          self.visitedBundleIDs.append(bid)
          if self.visitedBundleIDs.count > 8 {
            self.visitedBundleIDs.removeFirst(self.visitedBundleIDs.count - 8)
          }
          self.scope = ContextHarvester.scope(bid, activated.localizedName ?? "")
        }
      }
    }

    dictationTask = Task {
      var badge: (Phase, String)?
      defer {
        if activeSessionToken == token {
          dictationTask = nil
          appSwitchWatch?.cancel()
          appSwitchWatch = nil
          lockedStopDestination = nil
          stopGraceTask?.cancel()
          keepAliveTask?.cancel()
          keepAliveTask = nil
          capture.stop()
          _ = activeVault?.finalize(discard: false)
          activeVault = nil
          restorePlayback()
          cutoff?.cancel()
          visitedBundleIDs.removeAll()
          if let badge {
            finishWithBadge(badge.0, message: badge.1, token: token)
          } else {
            close()
          }
        }
      }
      do {
        let permission = AVCaptureDevice.authorizationStatus(for: .audio)
        log.info("mic status=\(permission.rawValue)")
        if permission == .notDetermined {
          notice = isToggle ? "首次听写需要麦克风权限，允许后再按一下热键" : "首次听写需要麦克风权限，允许后再按住热键"
          if inject { showConsole() }
          guard await AVCaptureDevice.requestAccess(for: .audio) else { throw SpeechError.denied }
          try Task.checkCancellation()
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
        let recentContext =
          initialBundle.isEmpty
          ? []
          : ((try? await database.recentOutputs(bundleID: initialBundle, maxAgeSeconds: 120, limit: 2)) ?? [])
        try Task.checkCancellation()
        initialRecentOutputs = (initialBundle, recentContext)

        // Prewarm LLM TLS + DeepSeek/OpenAI KV Prefix Cache & keep HTTP/2 alive every 5.5s during long speeches!
        let primaryModel = prefs.polishing ? prefs.models.first(where: { $0.id == prefs.main }) : nil
        let customStyle = prefs.customPolishPrompt
        if let primaryModel {
          let prewarmPrompt = CorrectionRequest.doubaoSystemPrompt(customStyle, compact: false)
          LLMCorrectionClient(store: keys).prewarm(primaryModel, systemPrompt: prewarmPrompt)
          keepAliveTask = Task { [keys] in
            while !Task.isCancelled {
              do { try await Task.sleep(for: .milliseconds(5500)) } catch { return }
              LLMCorrectionClient(store: keys).prewarm(primaryModel)
            }
          }
        }

        // Open crash-safe streaming audio vault BEFORE starting microphone so audio writes to disk from frame #1.
        let sessionRecordID = UUID()
        let vault = try? await archive.createVault(id: sessionRecordID)
        guard !Task.isCancelled else {
          _ = vault?.finalize(discard: true)
          return
        }
        activeVault = vault

        let draftTracker = LiveDraftTracker()
        let specPolisher = DualSlotSpeculativePolisher()
        activeDraftTracker = draftTracker
        activeSpecPolisher = specPolisher
        activeSpecLaunch = nil
        draftTracker.setUpdateObserver { [weak session = self] updated in
          Task { @MainActor in
            guard let session, session.activeSessionToken == token, session.activeDraftTracker != nil else { return }
            session.pushLiveCaption(updated)
          }
        }

        let selectedService = prefs.service
        let workspaceCopy = prefs.workspace
        let vocabCopy = prefs.vocabulary
        let keysCopy = keys
        let automatic = prefs.automatic
        let local = offlineProvider { [weak session = self] mode in
          await MainActor.run { [weak session] in
            guard let session, session.activeSessionToken == token, session.busy,
              !Task.isCancelled else { return }
            session.setLocal(mode)
          }
        }
        let resilient = ResilientASRSession(
          makeCloudProvider: { onPartial in
            if selectedService == .seed {
              return try VolcSeedASRClient(
                read: keysCopy.read, hotwords: initialWords, dialogContext: recentContext,
                enableNonstream: true, onPartial: onPartial)
            }
            guard let key = try keysCopy.read("ali") else { throw SpeechError.credentials }
            return AliyunFunASRClient(
              key: key, workspace: workspaceCopy, vocabulary: vocabCopy,
              hotwords: initialWords, qwen: selectedService == .qwen, onPartial: onPartial)
          },
          automaticOffline: automatic,
          localProvider: local,
          draftTracker: draftTracker,
          onNetworkDegraded: { [weak session = self] msg in
            await MainActor.run { [weak session] in
              guard let session, session.activeSessionToken == token, session.busy else { return }
              session.notice = msg
            }
          }
        )

        start = Date()
        let stream = try capture.start(vault: vault)
        log.info("capture started vault=\(vault != nil)")
        recording = true
        let retain = prefs.keepRecordings != false
        if prefs.pauseMusic != false {
          ducker.lower()
          playback.begin { [ducker] in ducker.lower() }
        } else if prefs.duck {
          ducker.lower()
        }

        // Supports continuous long-form dictation up to 10 minutes (600s)!
        cutoff = Task {
          try? await Task.sleep(for: .milliseconds(320))
          if !Task.isCancelled && phase == .wake { show(.listening) }
          try? await Task.sleep(for: .milliseconds(599_680))
          if !Task.isCancelled { stop() }
        }

        let (outcome, artifact) = try await resilient.run(
          audio: stream, vault: vault, retainOnSuccess: retain)
        try Task.checkCancellation()
        draftTracker.setUpdateObserver(nil)
        activeVault = nil
        if recording { stop() }
        let seconds = max(captureSeconds, artifact?.durationSeconds ?? 0)

        let dest = lockStopDestinationIfNeeded()

        switch outcome {
        case .preservedAudio(let partialText, let savedArtifact, _):
          specPolisher.cancelAll()
          let secLabel = Self.formatDuration(savedArtifact.durationSeconds)
          let placeholder =
            partialText.isEmpty
            ? "【录音已保全 · \(secLabel)】识别未完成，点击「重新转写」找回文字"
            : "\(partialText)\n\n【完整录音已保全 · \(secLabel)，联网后点「重新转写」补全】"
          var preserved = Record(
            partialText, placeholder, dest.scope, seconds: savedArtifact.durationSeconds,
            pendingAudio: true)
          preserved.id = savedArtifact.id
          preserved.pass1 = partialText
          preserved.bundleID = dest.bundleID
          preserved.appName = dest.appName.isEmpty ? initialAppName : dest.appName
          try await database.commitRecord(preserved, hits: [])
          recordVersion += 1
          await refreshPendingAudio()
          if let latestUsage = try? await archive.usage() { usage = latestUsage }
          try Task.checkCancellation()
          notice = "识别未完成，完整 \(secLabel) 录音已保全在语音记录，联网后一键「重新转写」即可找回"
          badge = (.offline, "录音已保全 · 点击收起")
          return

        case .completed(let raw, let usedLocal, let recovered):
          let pass = dest.index.pass.apply(raw)
          var result = pass.text
          if !usedLocal && localMode == nil {
            let polishTask = Task { @MainActor [self] () throws -> String in
              if let hit = await specPolisher.resolve(finalASR: pass.text, lexiconTerms: Set(dest.words)) {
                return hit.text
              }
              try Task.checkCancellation()
              let destRecent =
                dest.bundleID.isEmpty
                ? []
                : (dest.bundleID == initialBundle
                  ? recentContext
                  : ((try? await database.recentOutputs(
                    bundleID: dest.bundleID, maxAgeSeconds: 120, limit: 2)) ?? []))
              try Task.checkCancellation()
              return try await polish(
                pass, dest.scope, reference: dest.primarySnapshot,
                visitedSnapshots: dest.visitedSnapshots, words: dest.words,
                recentContext: destRecent)
            }
            do {
              result = try await DictationDeadline.value(
                of: polishTask, within: .seconds(min(24, 3 + pass.text.count / 80)))
            } catch {
              specPolisher.cancelAll()
              try Task.checkCancellation()
              notice = "润色未完成，已保留本机纠偏结果"
            }
          } else {
            specPolisher.cancelAll()
          }
          try Task.checkCancellation()
          result = finalizeSceneText(result, scene: dest.scope)

          var record = Record(raw, result, dest.scope, seconds: seconds)
          record.id = artifact?.id ?? sessionRecordID
          record.pass1 = pass.text
          record.bundleID = dest.bundleID
          record.appName = dest.appName.isEmpty ? initialAppName : dest.appName
          record.fixes = pass.fixes
          record.latencyMS = Int(-start.timeIntervalSinceNow * 1000)
          try await database.commitRecord(record, hits: pass.hits)
          if artifact != nil, let latestUsage = try? await archive.usage() {
            usage = latestUsage
          }
          try Task.checkCancellation()
          latest = record
          recordVersion += 1
          Task { await refreshProgression() }
          if !pass.hits.isEmpty {
            Task {
              do { try await refreshTerms(database) } catch { notice = error.localizedDescription }
            }
          }

          switch dest.delivery {
          case .inject(let target):
            guard !Privacy.blocked(dest.bundleID, deny: deny) else {
              throw CocoaError(.userCancelled)
            }
            let outcome = try await target.insert(result)
            try Task.checkCancellation()
            if outcome == .copiedFallback {
              notice = "上屏前焦点被弹窗或切窗改变，内容已存入剪贴板（⌘V 粘贴）"
            } else {
              if recovered {
                notice = usedLocal ? "弱网已由离线模型自动接管上屏" : "网络抖动已自动补全上屏"
              }
              listen(target, result, scene: dest.scope)
            }
          case .copyToClipboard(let hint):
            let board = NSPasteboard.general
            board.clearContents()
            notice =
              board.setString(result, forType: .string)
              ? hint
              : "复制失败，结果已保存在语音记录"
          case .blockedPrivacy(let hint):
            notice = hint
          case .inAppTrialNoCopy:
            break
          }

          badge = (.injected, "")
          VolcSeedASRClient.prewarmStandby()
        }
      } catch is CancellationError {
        if activeSessionToken == token {
          capture.stop()
          _ = activeVault?.finalize(discard: true)
          activeVault = nil
          restorePlayback()
          cutoff?.cancel()
        }
      } catch {
        if activeSessionToken == token {
          capture.stop()
          _ = activeVault?.finalize(discard: false)
          activeVault = nil
          restorePlayback()
          cutoff?.cancel()
          log.error(
            "failed type=\(String(describing: type(of: error)), privacy: .public) code=\((error as NSError).code, privacy: .public)"
          )
          notice = error.localizedDescription
          if prefs.sounds != false && phase != .offline && localMode == nil {
            sound.play(.offlineOrError)
          }
          if localMode != nil {
            badge = (.offline, error.localizedDescription)
          } else if (error as? SpeechError) == .credentials || (error as? SpeechError) == .denied {
            if inject { showConsole() }
          }
        }
      }
    }
  }

  static func formatDuration(_ seconds: Double) -> String {
    let total = max(1, Int(seconds.rounded()))
    if total < 60 { return "\(total) 秒" }
    let m = total / 60
    let s = total % 60
    return s == 0 ? "\(m) 分钟" : "\(m) 分 \(s) 秒"
  }
}
