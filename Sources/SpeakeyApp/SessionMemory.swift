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
    Task {
      do {
        let store = try await MemoryStore.open()
        database = store
        styles = try await store.styles()
        configureContext()
        try await refreshTerms(store)
        latest = try await store.history(limit: 1).first
        progression = try await store.progression()
        recordVersion += 1
        ready = true
      } catch { notice = error.localizedDescription }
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
  func listen(_ injector: TextInjector, _ text: String, scene: Scope) {
    guard let database else { return }
    listener?.cancel()
    listener = Task {
      guard let candidate = await injector.monitorEdit(of: text, scope: scene), !Task.isCancelled
      else { return }
      do {
        guard let found = try await database.observe(candidate) else { return }
        try await refreshTerms(database)
        guard !Task.isCancelled, idle, found.pending else { return }
        learned = found
        if panel == nil { panel = FloatingHUDPanel(self) }
        panel?.displayIsland(interactive: true)
        try? await Task.sleep(for: .milliseconds(2500))
        if learned?.id == found.id {
          learned = nil
          if idle { panel?.hideIsland() }
        }
      } catch { notice = error.localizedDescription }
    }
  }
  func polish(
    _ pass: Pass1Result, _ scene: Scope, reference: ContextSnapshot? = nil, words: [String] = [],
    force: Bool = false
  ) async throws -> String {
    guard prefs.polishing, let primary = prefs.models.first(where: { $0.id == prefs.main }) else {
      if force { throw SpeechError.credentials }
      return pass.text
    }
    if !force && pass.bypass(prefs.threshold) { return pass.text }
    let style = styles.first { $0.scope == scene }
    let request = CorrectionRequest(pass: pass, snapshot: reference, style: style, words: words)
    var result = try await LLMCorrectionClient().correct(
      request.encoded(), primary: primary, fallback: prefs.models.first { $0.id == prefs.backup },
      style: CorrectionRequest.systemPrompt(prefs.customPolishPrompt), threshold: 0)
    if style?.omitTrailingPeriod == true && result.last == "。" { result.removeLast() }
    return FaithfulnessGuard.checked(
      result, against: pass.text, preserveCode: style?.preserveCodeTokens ?? false,
      allowedIdentifiers: request.allowedIdentifiers)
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
}
