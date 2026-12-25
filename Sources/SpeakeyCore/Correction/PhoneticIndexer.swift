import CoreFoundation
import Foundation

public struct PhoneticIndexer: Sendable {
  public let normal: String, fuzzy: String
  public init(_ text: String) {
    let value = NSMutableString(string: text)
    if text.unicodeScalars.contains(where: { $0.value > 127 }) {
      CFStringTransform(value, nil, kCFStringTransformMandarinLatin, false)
      CFStringTransform(value, nil, kCFStringTransformStripCombiningMarks, false)
    }
    normal = value.lowercased
    fuzzy = normal.split(separator: " ").map { component in
      var s = String(component)
      for (from, to) in [("zh", "z"), ("ch", "c"), ("sh", "s"), ("n", "l")] where s.hasPrefix(from)
      {
        s = to + String(s.dropFirst(from.count))
        break
      }
      if s.hasSuffix("ing") || s.hasSuffix("eng") { s.removeLast() }
      return s
    }.joined(separator: " ")
  }
}

public struct HotwordBuilder: Sendable {
  private let scene: [String], global: [String]
  public init(_ terms: [Term], scope: Scope, now: Date = Date()) {
    let sorted = terms.filter { !$0.pending }.sorted { $0.weight(at: now) > $1.weight(at: now) }
    scene = sorted.filter { $0.scope == scope }.map(\.word)
    global = sorted.filter { $0.scope == .ALL }.map(\.word)
  }
  public func build(_ context: [String]) -> [String] {
    var seen = Set<String>()
    var result = [String]()
    func add(_ list: [String], _ limit: Int) {
      let end = min(50, result.count + limit)
      for word in list.prefix(100) {
        if result.count == end { break }
        let clean = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty && clean.count <= 64 && seen.insert(clean.lowercased()).inserted {
          result.append(clean)
        }
      }
    }
    add(context, 20)
    add(scene, 20)
    add(global, 10)
    add(scene, 50)
    add(global, 50)
    add(context, 50)
    return result
  }
}

public struct Pass1Result: Sendable {
  public var text: String, fixes = [AppliedFix](), hits = Set<UUID>(), ambiguous = false
  public var list: Bool { Self.listCue(text) }
  public static func listCue(_ text: String) -> Bool {
    ["第一", "第二", "首先", "其次", "最后", "列出", "清单", "分点", "一是", "二是", "\n"].contains(
      where: text.contains)
      || text.range(of: #"(?:^|\s)\d+[、.)]\s"#, options: .regularExpression) != nil
  }
  // Suspicion routes to contextual review only. Never globally replace a valid word.
  private var needsContext: Bool {
    guard text.count >= 6 else { return false }
    if text.range(of: #"^\s*([一-龥])\1"#, options: .regularExpression) != nil { return true }
    guard text.count >= 10 else { return false }
    return text.dropLast().contains(where: { "，,。？！；".contains($0) })
      || ["而且", "还有", "但是", "不过", "并且", "同时"].contains(where: text.contains)
  }

  public func bypass(_ threshold: Int) -> Bool {
    threshold > 0 && text.count <= threshold && !ambiguous && !list && !needsContext
      && !["呃", "嗯", "那个", "就是说", "然后然后", "不对", "改成", "说错", "我是说", "纠正", "应该是"].contains(
        where: text.contains)
  }
}
public struct Pass1: Sendable {
  private struct Node: Sendable {
    var next = [Character: Int]()
    var term: Term?
  }
  private var nodes = [Node()], sounds = [String: [Term]]()
  private static func latin(_ c: Character) -> Bool {
    c.isASCII && (c.isLetter || c.isNumber || c == "_")
  }
  private static func han(_ c: Character) -> Bool {
    c.unicodeScalars.count == 1 && (0x3400...0x9fff).contains(c.unicodeScalars.first!.value)
  }
  public init(_ terms: [Term], scope: Scope) {
    for t in terms where !t.pending && (t.scope == scope || t.scope == .ALL) {
      let key = t.source ?? t.word
      var node = 0
      for c in key {
        if let next = nodes[node].next[c] {
          node = next
        } else {
          let next = nodes.count
          nodes[node].next[c] = next
          nodes.append(Node())
          node = next
        }
      }
      if nodes[node].term == nil || t.scope == scope { nodes[node].term = t }
      if (2...12).contains(key.count) && key.allSatisfy(Self.han) {
        sounds[PhoneticIndexer(key).fuzzy, default: []].append(t)
      }
    }
  }
  public func apply(_ text: String) -> Pass1Result {
    let chars = Array(text)
    var i = 0
    var out = Pass1Result(text: "")
    while i < chars.count {
      let start = i
      var chosen: Term?
      var node = 0
      var end = start
      if start == 0 || !Self.latin(chars[start]) || !Self.latin(chars[start - 1]) {
        while end < chars.count, let next = nodes[node].next[chars[end]] {
          end += 1
          node = next
          guard let term = nodes[node].term else { continue }
          if Self.latin(chars[end - 1]) && end < chars.count && Self.latin(chars[end]) { continue }
          if chosen?.scope != .ALL && chosen != nil && term.scope == .ALL { continue }
          chosen = term
          i = end
        }
      }
      // Only replace an entire bounded Han run. Homophones with multiple targets abstain.
      if chosen == nil && !sounds.isEmpty && Self.han(chars[i])
        && (i == 0 || !Self.han(chars[i - 1]))
      {
        var end = i + 1
        while end < chars.count && end - i <= 12 && Self.han(chars[end]) { end += 1 }
        if (2...12).contains(end - i),
          let matches = sounds[PhoneticIndexer(String(chars[i..<end])).fuzzy]
        {
          if Set(matches.map(\.word)).count == 1 {
            chosen = matches[0]
            i = end
          } else {
            out.ambiguous = true
          }
        }
      }
      if let chosen {
        let old = String(chars[start..<i])
        out.hits.insert(chosen.id)
        if old != chosen.word {
          out.fixes.append(.init(id: chosen.id, source: old, word: chosen.word))
        }
        out.text += chosen.word
      } else {
        out.text.append(chars[i])
        i += 1
      }
    }
    return out
  }
}
