import AppKit
import SpeakeyCore
import SwiftUI

struct SceneIndex: Sendable {
  let pass: Pass1, hot: HotwordBuilder
  init(_ terms: [Term], _ scope: Scope) {
    pass = Pass1(terms, scope: scope)
    hot = HotwordBuilder(terms, scope: scope)
  }
}

extension Session {
  func load() {
    VolcSeedASRClient.prewarmStandby()
    Task {
      do {
        let store = try await MemoryStore.open()
        database = store
        styles = try await store.styles()
        configureContext()
        try await refreshTerms(store)
        await recoverOrphanedAudio(store)
        latest = try await store.history(limit: 1).first
        progression = try await store.progression()
        pendingAudioRecords = try await store.pendingAudioRecords()
        if let currentUsage = try? await archive.usage() { usage = currentUsage }
        recordVersion += 1
        ready = true
      } catch { notice = error.localizedDescription }
    }
  }

  /// Scans `Recordings/` on startup for any `.part.wav` files left behind by a crash or forced quit,
  /// repairs their WAV headers, and registers them as one-click recoverable records.
  private func recoverOrphanedAudio(_ store: MemoryStore) async {
    let salvaged = await archive.recoverOrphanedParts()
    guard !salvaged.isEmpty else { return }
    for item in salvaged {
      let label = Self.formatDuration(item.durationSeconds)
      var record = Record(
        "", "【上次异常退出已保全录音 · \(label)】点击「重新转写」找回文字", .CODE,
        seconds: item.durationSeconds, pendingAudio: true)
      record.id = item.id
      record.appName = "异常恢复"
      try? await store.commitRecord(record, hits: [])
    }
    notice = "已自动保全上次未完成的 \(salvaged.count) 段录音，可在语音记录一键「重新转写」"
  }

  func refreshPendingAudio() async {
    guard let database else { return }
    if let items = try? await database.pendingAudioRecords() {
      pendingAudioRecords = items
    }
  }

  func refreshProgression() async {
    guard let database else { return }
    do { progression = try await database.progression() } catch {
      notice = error.localizedDescription
    }
  }

  var deny: Set<String> {
    Set(
      (prefs.excluded ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" })
        .map(String.init))
  }

  func configureContext() {
    listener?.cancel()
    harvester.configure(
      ContextOptions(
        input: prefs.inputContext ?? true, docs: prefs.screenContext ?? false,
        chat: prefs.screenContext ?? styles.first { $0.scope == .CHAT }?.deepContextEnabled
          ?? false,
        code: prefs.screenContext ?? styles.first { $0.scope == .CODE }?.deepContextEnabled
          ?? false,
        clipboard: prefs.clipboard ?? false, deny: deny))
  }

  func refreshTerms(_ db: MemoryStore) async throws {
    revision += 1
    let ticket = revision
    let all = try await db.terms()
    let updated = await Task.detached {
      Dictionary(
        uniqueKeysWithValues: [Scope.CODE, .CHAT, .DOCS].map { ($0, SceneIndex(all, $0)) })
    }.value
    guard ticket == revision else { return }
    terms = all
    indexes = updated
  }

  func saveManual(_ entries: [Term]) async throws -> SaveBatchResult {
    guard let database else { throw MemoryError.invalid }
    let result = try await database.saveManual(entries)
    try await refreshTerms(database)
    return result
  }

  func mutate(_ action: @escaping @Sendable (MemoryStore) async throws -> Void) {
    guard let database else {
      notice = "记忆库尚未就绪"
      return
    }
    Task {
      do {
        try await action(database)
        try await refreshTerms(database)
      } catch { notice = error.localizedDescription }
    }
  }

  func saveStyle(_ style: StyleProfile) {
    guard let database else { return }
    Task {
      do {
        try await database.save(style)
        styles = try await database.styles()
        configureContext()
        notice = "已保存场景设置"
      } catch { notice = error.localizedDescription }
    }
  }

  func resolve(_ term: Term, confirm: Bool) {
    if learned?.id == term.id {
      learned = nil
      if !demo { panel?.hideIsland() }
    }
    if confirm { mutate { try await $0.confirm(term.id) } } else { deleteTerm(term.id) }
  }

  func deleteTerm(_ id: UUID) {
    guard idle, let database else { return }
    deletingTerm = true
    Task {
      defer { deletingTerm = false }
      do {
        try await database.remove(id)
        try await refreshTerms(database)
        notice = "词条已删除"
      } catch { notice = error.localizedDescription }
    }
  }

  func finalizeSceneText(_ text: String, scene: Scope) -> String {
    let omit = styles.first { $0.scope == scene }?.omitTrailingPeriod ?? (scene == .CHAT)
    return ChatPunctuationNormalizer.normalize(text, scope: scene, omitTrailingPeriod: omit)
  }

  func listen(_ injector: TextInjector, _ text: String, scene: Scope) {
    guard let database else { return }
    listener?.cancel()
    listener = Task {
      guard let candidate = await injector.monitorEdit(of: text, scope: scene), !Task.isCancelled
      else { return }
      do {
        guard let found = try await database.observe(candidate, autoConfirm: true) else { return }
        try await refreshTerms(database)
        guard !Task.isCancelled, idle else { return }
        learned = found
        if panel == nil { panel = FloatingHUDPanel(self) }
        panel?.displayIsland(interactive: true)
        try? await Task.sleep(for: .milliseconds(3600))
        if learned?.id == found.id {
          learned = nil
          if idle { panel?.hideIsland() }
        }
      } catch { notice = error.localizedDescription }
    }
  }

  func polish(
    _ pass: Pass1Result, _ scene: Scope, reference: ContextSnapshot? = nil, words: [String] = [],
    recentContext: [String] = [], force: Bool = false
  ) async throws -> String {
    guard prefs.polishing, let primary = prefs.models.first(where: { $0.id == prefs.main }) else {
      if force { throw SpeechError.credentials }
      return finalizeSceneText(pass.text, scene: scene)
    }
    // Custom polish style affects ONLY polish effect, NEVER bypass/routing strategy.
    if !force && pass.bypass(prefs.threshold) {
      return finalizeSceneText(pass.text, scene: scene)
    }
    let style = styles.first { $0.scope == scene }
    let request = CorrectionRequest(
      pass: pass, snapshot: reference, style: style, words: words, recentContext: recentContext)
    let compact = CorrectionRequest.isCompactSingleClause(pass.text)
    let result = try await LLMCorrectionClient(store: keys).correct(
      request.xmlUserContent(), primary: primary,
      fallback: prefs.models.first { $0.id == prefs.backup },
      style: CorrectionRequest.doubaoSystemPrompt(prefs.customPolishPrompt, compact: compact),
      threshold: 0)
    let checked = FaithfulnessGuard.checked(
      result, against: pass.text, preserveCode: style?.preserveCodeTokens ?? false,
      allowedIdentifiers: request.allowedIdentifiers)
    return finalizeSceneText(checked, scene: scene)
  }

  func repolish(_ item: Record) {
    guard let database, repolishing.insert(item.id).inserted else { return }
    Task {
      defer { repolishing.remove(item.id) }
      do {
        let pass = Pass1([], scope: item.scope).apply(item.pass1)
        let result = try await polish(pass, item.scope, words: item.fixes.map(\.word), force: true)
        try await database.updateResult(item.id, result)
        if latest?.id == item.id { latest?.result = result }
        recordVersion += 1
        await refreshProgression()
      } catch { notice = error.localizedDescription }
    }
  }

  /// One-click recovery for preserved or offline recordings: reads the saved WAV from disk,
  /// retranscribes via cloud chunked ASR (falling back to chunked local ASR if enabled),
  /// runs Pass1 + Doubao-grade polish, updates SQLite, and copies the recovered text to clipboard.
  func retryTranscribe(_ item: Record) {
    guard let database, retranscribing.insert(item.id).inserted else { return }
    Task {
      defer { retranscribing.remove(item.id) }
      do {
        let pcm = try await archive.loadPCM(id: item.id)
        guard !pcm.isEmpty else {
          notice = "未找到可转写的本地录音内容"
          return
        }
        let index = indexes[item.scope] ?? SceneIndex(terms, item.scope)
        let words = index.hot.build([])
        let selectedService = prefs.service
        let workspaceCopy = prefs.workspace
        let vocabCopy = prefs.vocabulary
        let keysCopy = keys
        let local = offlineProvider
        let resilient = ResilientASRSession(
          makeCloudProvider: { onPartial in
            if selectedService == .seed {
              return try VolcSeedASRClient(
                read: keysCopy.read, hotwords: words, enableNonstream: true, onPartial: onPartial)
            }
            guard let key = try keysCopy.read("ali") else { throw SpeechError.credentials }
            return AliyunFunASRClient(
              key: key, workspace: workspaceCopy, vocabulary: vocabCopy,
              hotwords: words, qwen: selectedService == .qwen, onPartial: onPartial)
          },
          automaticOffline: prefs.automatic,
          localProvider: local
        )

        var rawText: String? = await resilient.replayCloudChunked(pcm: pcm)
        var usedLocal = false
        if rawText == nil && prefs.automatic {
          rawText = try? await local.transcribePCM(pcm)
          usedLocal = rawText != nil
        }
        guard let raw = rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
          notice = "仍无法连接转写服务，录音依然安全保存在本机"
          return
        }
        let pass = index.pass.apply(raw)
        var finalText = pass.text
        if !usedLocal {
          do {
            finalText = try await polish(pass, item.scope, words: words)
          } catch {
            // Keep local Pass1 output if LLM is unreachable.
          }
        }
        finalText = finalizeSceneText(finalText, scene: item.scope)
        try await database.updateTranscript(
          item.id, raw: raw, pass1: pass.text, result: finalText,
          fixes: pass.fixes, hits: pass.hits, pendingAudio: false)
        if latest?.id == item.id {
          latest?.raw = raw
          latest?.pass1 = pass.text
          latest?.result = finalText
          latest?.pendingAudio = false
        }
        let board = NSPasteboard.general
        board.clearContents()
        _ = board.setString(finalText, forType: .string)
        recordVersion += 1
        await refreshPendingAudio()
        await refreshProgression()
        if !pass.hits.isEmpty {
          try? await refreshTerms(database)
        }
        notice = "已重新转写并复制（\(finalText.count) 字）"
      } catch {
        notice = "重新转写失败：\(error.localizedDescription)"
      }
    }
  }
}
