import Foundation

/// Eliminates stiff "AI / boomer punctuation" (`老年人标点味`) in IM chat windows (`Scope.CHAT`):
/// 1. Strips trailing formal full-width periods (`。`) at the end of lines and messages while keeping
///    expressive terminal marks (`？`, `！`, `~`, `…`) and preserving ASCII periods in code/versions/URLs.
/// 2. Softens stiff textbook semicolons (`；`) into natural commas (`，`) so chat bubbles never read like essays.
/// 3. Replaces mechanical commas right after brief conversational acknowledgements on short single-clause
///    chat replies (`"好的，我马上看一下。"` -> `"好的 我马上看一下"`), matching authentic IM typing habits.
public enum ChatPunctuationNormalizer {
  private static let ackOpeners = [
    "没问题", "可以的", "好的", "好嘞", "好滴", "好呀", "好吧", "行吧", "对的", "对呀", "是的",
    "嗯嗯", "嗯呐", "哦哦", "收到", "明白", "了解", "可以",
    "OK", "Ok", "ok",
    "好", "行", "对", "嗯", "哦", "噢",
  ]

  public static func normalize(
    _ text: String,
    scope: Scope,
    omitTrailingPeriod: Bool = true
  ) -> String {
    guard scope == .CHAT, omitTrailingPeriod, !text.isEmpty else { return text }

    let lines = text.components(separatedBy: "\n")
    let transformed = lines.map { normalizeLine($0) }
    return transformed.joined(separator: "\n")
  }

  private static func normalizeLine(_ rawLine: String) -> String {
    guard !rawLine.isEmpty else { return rawLine }

    // Preserve trailing horizontal whitespace if any, though dictation outputs are normally trimmed.
    var line = rawLine

    // 1. Replace stiff Chinese semicolons (`；`) with natural commas (`，`), or strip if at line end.
    if line.contains("；") {
      line = line.replacingOccurrences(of: #"；+\s*$"#, with: "", options: .regularExpression)
      line = line.replacingOccurrences(of: "；", with: "，")
    }

    // 2. Strip trailing formal full-width Chinese periods (`。`) at the end of a chat line.
    while line.hasSuffix("。") {
      line.removeLast()
    }

    // 3. Soften mechanical comma right after a brief conversational acknowledgement on a short single-clause chat reply:
    // e.g. "好的，我马上看" -> "好的 我马上看", "收到，下午 3 点见" -> "收到 下午 3 点见".
    // Never touch multi-clause lines, URLs, backtick code, or lines with colons/lists.
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.count <= 24,
      !trimmed.contains("http://"), !trimmed.contains("https://"), !trimmed.contains("`")
    {
      for opener in ackOpeners {
        guard trimmed.hasPrefix(opener) else { continue }
        let afterOpener = trimmed.dropFirst(opener.count)
        guard let punct = afterOpener.first, punct == "，" || punct == "、" else { continue }
        let rest = afterOpener.dropFirst().trimmingCharacters(in: .whitespaces)
        // Only replace with a space if the remainder is a clean single clause without further internal commas/colons.
        let internalPunct = CharacterSet(charactersIn: "，、；：:")
        if !rest.isEmpty, rest.count <= 20,
          rest.unicodeScalars.allSatisfy({ !internalPunct.contains($0) })
        {
          return "\(opener) \(rest)"
        }
        break
      }
    }

    return line
  }
}
