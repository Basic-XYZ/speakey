import Foundation

/// Non-destructive Dual-Slot Speculative Polisher + 4-Whitelist Guarded Patch Reuse:
/// - Slot 1 (`primary`) launches at `t = 0ms` on stop using the latest streaming draft (overlaps LLM with ASR tail wait).
/// - Slot 2 (`hedge`) launches alongside Slot 1 if an intermediate ASR frame updates trailing words, NEVER cancelling Slot 1.
/// - When authoritative ASR text lands:
///   1) Exact/normalized equivalence (`canReuseSpeculativeResult`) returns the already-in-flight result with 0ms extra wait!
///   2) Tiny benign differences (`punctTone`, `itnEq`, closed `tailParticle`, unique-anchor 1–3 char `midSub`)
///      patch the speculative output in 0ms without paying another LLM round-trip!
@MainActor
public final class DualSlotSpeculativePolisher {
  public struct Outcome: Sendable {
    public let text: String
    public let elapsedMs: Int
    public init(text: String, elapsedMs: Int) {
      self.text = text
      self.elapsedMs = elapsedMs
    }
  }

  private struct Slot {
    var draft: String = ""
    var task: Task<Outcome?, Never>?
  }

  private var primary = Slot()
  private var hedge = Slot()

  public init() {}

  public func setPrimary(draft: String, launch: @escaping @Sendable (String) async -> Outcome?) {
    let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    primary.task?.cancel()
    primary = Slot(draft: clean, task: Task { await launch(clean) })
  }

  public func offerIntermediate(
    draft: String, launch: @escaping @Sendable (String) async -> Outcome?
  ) {
    let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    if !primary.draft.isEmpty
      && Self.canReuseSpeculativeResult(speculativeDraft: primary.draft, finalASRTranscript: clean)
    {
      return
    }
    if !hedge.draft.isEmpty
      && Self.canReuseSpeculativeResult(speculativeDraft: hedge.draft, finalASRTranscript: clean)
    {
      return
    }
    if primary.task == nil {
      primary = Slot(draft: clean, task: Task { await launch(clean) })
    } else {
      hedge.task?.cancel()
      hedge = Slot(draft: clean, task: Task { await launch(clean) })
    }
  }

  /// Resolves an already-in-flight speculative polish against `finalASR`:
  /// returns `(text, mode)` on direct hit or guarded patch reuse, or `nil` if a fresh polish is required.
  public func resolve(
    finalASR: String, lexiconTerms: Set<String> = []
  ) async -> (text: String, hitKind: String)? {
    // 1. Check exact / narrow-ITN equivalence first (hedge preferred over primary).
    if let task = hedge.task,
      Self.canReuseSpeculativeResult(speculativeDraft: hedge.draft, finalASRTranscript: finalASR)
    {
      primary.task?.cancel()
      primary = Slot()
      let res = await task.value
      hedge = Slot()
      if let text = res?.text, !text.isEmpty { return (text, "hit-hedge") }
      return nil
    }
    if let task = primary.task,
      Self.canReuseSpeculativeResult(speculativeDraft: primary.draft, finalASRTranscript: finalASR)
    {
      hedge.task?.cancel()
      hedge = Slot()
      let res = await task.value
      primary = Slot()
      if let text = res?.text, !text.isEmpty { return (text, "hit-primary") }
      return nil
    }

    // 2. Check 4-whitelist 0ms guarded patch reuse against hedge then primary.
    let candidates: [(name: String, slot: Slot)] = [("hedge", hedge), ("primary", primary)]
    for candidate in candidates {
      guard let task = candidate.slot.task, !candidate.slot.draft.isEmpty else { continue }
      let diffKind = Self.classifyDiff(specDraft: candidate.slot.draft, finalASR: finalASR)
      guard ["punctTone", "itnEq", "tailParticle", "midSub"].contains(diffKind) else { continue }
      if let res = await task.value,
        let patched = Self.guardedPatchReuse(
          specDraft: candidate.slot.draft,
          finalASR: finalASR,
          specOutput: res.text,
          lexiconTerms: lexiconTerms)
      {
        cancelAll()
        return (patched.output, "patch-\(candidate.name)-\(patched.kind)")
      }
    }

    cancelAll()
    return nil
  }

  public func cancelAll() {
    primary.task?.cancel()
    primary = Slot()
    hedge.task?.cancel()
    hedge = Slot()
  }

  // MARK: - Deterministic Equivalence & 4-Whitelist Guarded Patch

  private nonisolated static let tailParticles: Set<Character> = ["了", "吧", "的", "啦", "哦", "呗"]

  private nonisolated static func isASCIIWordScalar(_ s: UnicodeScalar) -> Bool {
    (s.value >= 0x30 && s.value <= 0x39)
      || (s.value >= 0x41 && s.value <= 0x5A)
      || (s.value >= 0x61 && s.value <= 0x7A)
      || s.value == 0x5F
  }

  private nonisolated static func isHan(_ ch: Character) -> Bool {
    guard let v = ch.unicodeScalars.first?.value else { return false }
    return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
  }

  private nonisolated static func baseKey(_ text: String, normalizeNarrowITN: Bool) -> String {
    var core = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !core.isEmpty else { return "" }
    while let last = core.last, last == "." || last == "," || last == "。" || last == "，" {
      core.removeLast()
    }
    let neutralPause: Set<Character> = ["，", "。", "、"]
    var folded: [Character] = []
    folded.reserveCapacity(core.count)
    var pendingSpace = false
    var lastWasASCII = false
    for ch in core where !neutralPause.contains(ch) {
      if ch == " " || ch == "\t" {
        pendingSpace = true
        continue
      }
      let norm: Character = {
        guard let v = ch.unicodeScalars.first?.value, (0xFF01...0xFF5E).contains(v),
          v != 0xFF0C, let m = UnicodeScalar(v - 0xFEE0)
        else { return ch }
        return Character(m)
      }()
      let curIsWord = norm.unicodeScalars.first.map(isASCIIWordScalar) ?? false
      if pendingSpace {
        if lastWasASCII && curIsWord { folded.append(" ") }
        pendingSpace = false
      }
      folded.append(norm)
      lastWasASCII = curIsWord
    }
    guard normalizeNarrowITN else { return String(folded) }
    let itnMap: [Character: Character] = [
      "二": "2", "三": "3", "四": "4", "五": "5", "六": "6", "七": "7", "八": "8", "九": "9",
    ]
    let numAdj = Set("0123456789零〇一二两三四五六七八九十百千万亿.")
    let units: [[Character]] = [
      ["分", "钟"], ["小", "时"], ["点"], ["个"], ["号"], ["月"], ["天"], ["次"], ["年"],
    ]
    var out = ""
    out.reserveCapacity(folded.count)
    for i in 0..<folded.count {
      if let d = itnMap[folded[i]],
        (i == 0
          || (!numAdj.contains(folded[i - 1])
            && !(i >= 2 && folded[i - 1] == "点" && numAdj.contains(folded[i - 2])))),
        let unit = units.first(where: { folded[(i + 1)...].starts(with: $0) }),
        !(unit == ["点"] && i + 1 + unit.count < folded.count
          && numAdj.contains(folded[i + 1 + unit.count]))
      {
        out.append(d)
      } else {
        out.append(folded[i])
      }
    }
    return out
  }

  public nonisolated static func canReuseSpeculativeResult(
    speculativeDraft: String, finalASRTranscript: String
  ) -> Bool {
    let a = baseKey(speculativeDraft, normalizeNarrowITN: true)
    return !a.isEmpty && a == baseKey(finalASRTranscript, normalizeNarrowITN: true)
  }

  private struct DiffInfo: Sendable {
    let kind: String
    let prefixLen: Int
    let suffixLen: Int
    let dArr: [Character]
    let fArr: [Character]
    let oldSpan: [Character]
    let newSpan: [Character]
    let fTone: Character?
  }

  private nonisolated static func analyzeDiff(specDraft: String, finalASR: String) -> DiffInfo {
    let dBase = baseKey(specDraft, normalizeNarrowITN: false)
    let fBase = baseKey(finalASR, normalizeNarrowITN: false)
    let dArr = Array(dBase)
    let fArr = Array(fBase)
    guard !dArr.isEmpty, !fArr.isEmpty, dBase != fBase else {
      return DiffInfo(
        kind: "none", prefixLen: 0, suffixLen: 0, dArr: dArr, fArr: fArr,
        oldSpan: [], newSpan: [], fTone: nil)
    }
    var p = 0
    while p < dArr.count && p < fArr.count && dArr[p] == fArr[p] { p += 1 }
    var s = 0
    while s < (dArr.count - p) && s < (fArr.count - p)
      && dArr[dArr.count - 1 - s] == fArr[fArr.count - 1 - s]
    {
      s += 1
    }
    let oldSpan = Array(dArr[p..<(dArr.count - s)])
    let newSpan = Array(fArr[p..<(fArr.count - s)])
    let stripTone: (String) -> String = {
      var c = $0
      while let last = c.last, last == "?" || last == "!" { c.removeLast() }
      return c
    }
    let fLast = fBase.last
    let kind: String = {
      if baseKey(specDraft, normalizeNarrowITN: true)
        == baseKey(finalASR, normalizeNarrowITN: true)
      {
        return "itnEq"
      }
      if let t = fLast, (t == "?" || t == "!"), stripTone(dBase) == stripTone(fBase) {
        return "punctTone"
      }
      if oldSpan.isEmpty && s == 0 && !newSpan.isEmpty {
        return (newSpan.count == 1 && tailParticles.contains(newSpan[0]))
          ? "tailParticle" : "tailAppend"
      }
      if newSpan.isEmpty && s == 0 && !oldSpan.isEmpty { return "tailDrop" }
      if oldSpan.count == newSpan.count && (1...3).contains(oldSpan.count)
        && oldSpan.allSatisfy(isHan) && newSpan.allSatisfy(isHan)
        && zip(oldSpan, newSpan).allSatisfy({ $0 != $1 })
      {
        return "midSub"
      }
      return "multi"
    }()
    return DiffInfo(
      kind: kind, prefixLen: p, suffixLen: s, dArr: dArr, fArr: fArr,
      oldSpan: oldSpan, newSpan: newSpan, fTone: fLast)
  }

  public nonisolated static func classifyDiff(specDraft: String, finalASR: String) -> String {
    analyzeDiff(specDraft: specDraft, finalASR: finalASR).kind
  }

  public nonisolated static func guardedPatchReuse(
    specDraft: String, finalASR: String, specOutput: String, lexiconTerms: Set<String> = []
  ) -> (output: String, kind: String)? {
    let outTrim = specOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    let a = analyzeDiff(specDraft: specDraft, finalASR: finalASR)
    guard !outTrim.isEmpty, !a.dArr.isEmpty, !a.fArr.isEmpty else { return nil }

    func hasDisqualifier(_ windows: [String], blockNegQ: Bool) -> Bool {
      let selfRepairs = ["不对", "不是", "改成", "改为", "改到", "算了", "重说", "更正", "我是说", "不要"]
      let qOrNeg = ["不", "没", "无", "非", "否", "别", "勿", "吗", "呢", "么", "啥", "谁", "哪", "几", "怎", "?", "？"]
      for w in windows {
        if selfRepairs.contains(where: { w.contains($0) }) { return true }
        if blockNegQ && qOrNeg.contains(where: { w.contains($0) }) { return true }
      }
      for term in lexiconTerms where !term.isEmpty {
        if windows.contains(where: { $0.localizedCaseInsensitiveContains(term) }) { return true }
      }
      return false
    }

    switch a.kind {
    case "punctTone":
      let okTone =
        (a.fTone == "?")
        ? (outTrim.last == "?" || outTrim.last == "？")
        : (outTrim.last == "!" || outTrim.last == "！")
      return okTone ? (outTrim, a.kind) : nil
    case "itnEq":
      return (outTrim, a.kind)
    case "midSub":
      let (p, s) = (a.prefixLen, a.suffixLen)
      guard p >= 1, s >= 1, (p + s) >= 5 else { return nil }
      var (lLen, rLen) = (min(p, 3), min(s, 3))
      while lLen + rLen < 5 {
        if p > lLen && lLen < 4 {
          lLen += 1
        } else if s > rLen && rLen < 4 {
          rLen += 1
        } else {
          break
        }
      }
      guard lLen + rLen >= 5 else { return nil }
      let leftCtx = String(a.dArr[(p - lLen)..<p])
      let rightCtx = String(a.dArr[(p + a.oldSpan.count)..<(p + a.oldSpan.count + rLen)])
      let oldStr = String(a.oldSpan)
      let newStr = String(a.newSpan)
      let needle = leftCtx + oldStr + rightCtx
      guard let firstR = outTrim.range(of: needle),
        outTrim.range(of: needle, range: firstR.upperBound..<outTrim.endIndex) == nil
      else { return nil }
      let dWin = String(a.dArr[max(0, p - 4)..<min(a.dArr.count, p + a.oldSpan.count + 4)])
      let fWin = String(a.fArr[max(0, p - 4)..<min(a.fArr.count, p + a.newSpan.count + 4)])
      guard !hasDisqualifier([dWin, fWin], blockNegQ: false) else { return nil }
      var patched = outTrim
      patched.replaceSubrange(firstR, with: leftCtx + newStr + rightCtx)
      return (patched, a.kind)
    case "tailParticle":
      guard a.dArr.count >= 4, let particle = a.newSpan.first else { return nil }
      let tail4 = String(a.dArr.suffix(4))
      guard tail4.allSatisfy(isHan) else { return nil }
      var stripped = outTrim
      var suffix = ""
      if stripped.hasSuffix("。") {
        suffix = "。"
        stripped.removeLast()
      } else if stripped.hasSuffix(".") && !stripped.hasSuffix("..") {
        suffix = "."
        stripped.removeLast()
      }
      guard stripped.hasSuffix(tail4) else { return nil }
      let wins = [String(a.dArr.suffix(6)), String(a.fArr.suffix(6)), String(stripped.suffix(6))]
      guard !hasDisqualifier(wins, blockNegQ: true) else { return nil }
      return (stripped + String(particle) + suffix, a.kind)
    default:
      return nil
    }
  }
}
