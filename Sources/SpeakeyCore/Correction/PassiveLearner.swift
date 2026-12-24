import Foundation
import NaturalLanguage

public enum PassiveLearner {
  public static func candidate(_ before: String, _ after: String, scope: Scope) -> Term? {
    guard before != after, abs(before.count - after.count) <= 32 else { return nil }
    let left = before.commonPrefix(with: after)
    let x = String(before.dropFirst(left.count))
    let y = String(after.dropFirst(left.count))
    let suffix = zip(x.reversed(), y.reversed()).prefix { $0 == $1 }.count
    var old = String(x.dropLast(suffix))
    var new = String(y.dropLast(suffix))
    guard !old.isEmpty, !new.isEmpty else { return nil }
    func ascii(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_") }
    if old.first.map(ascii) == true && new.first.map(ascii) == true {
      let prefix = String(left.reversed().prefix(while: ascii).reversed())
      let tail = String(before.suffix(suffix).prefix(while: ascii))
      old = prefix + old + tail
      new = prefix + new + tail
    }
    // A one-character Han replacement could change every occurrence of a common character.
    if old.count == 1 && !ascii(old.first!) {
      if let previous = left.last, previous.isLetter && !previous.isASCII {
        old = String(previous) + old
        new = String(previous) + new
      } else if let next = before.suffix(suffix).first, next.isLetter && !next.isASCII {
        old.append(next)
        new.append(next)
      } else {
        return nil
      }
    }
    let tokenizer = NLTokenizer(unit: .word)
    for value in [old, new] {
      guard value.count <= 32, !value.contains("\n"), !value.contains("->"), !value.contains("→"),
        !Privacy.sensitive(value)
      else { return nil }
      tokenizer.string = value
      guard (1...3).contains(tokenizer.tokens(for: value.startIndex..<value.endIndex).count) else {
        return nil
      }
    }
    guard var term = Term(old + " -> " + new, scope, pending: true), term.source != term.word else {
      return nil
    }
    term.origin = .auto_diff
    return term
  }
}
