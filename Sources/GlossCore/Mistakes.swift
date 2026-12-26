import Foundation

/// One line of a daily `錯誤紀錄/YYYY-MM-DD.md` file:
/// ``- `original` → `fix` — 中文說明 #類別``
public struct Mistake: Equatable, Hashable, Sendable {
    public var day: Day?
    public var original: String
    public var fix: String
    public var explanation: String
    public var categories: [String]
}

public enum MistakeCategory {
    public static let known = ["冠詞", "動詞形式", "單複數", "拼字", "用字", "介系詞", "句型"]
}

public enum MistakeParser {
    /// Parses every mistake line in a file. Lines that do not match are skipped.
    public static func parse(_ text: String, day: Day?) -> [Mistake] {
        Markdown.lines(text).compactMap { parseLine($0, day: day) }
    }

    /// The day from a file name such as `2026-01-31.md`.
    static func day(fromFileName name: String) -> Day? {
        name.hasSuffix(".md") ? Day(iso: String(name.dropLast(3))) : nil
    }

    static func parseLine(_ line: some StringProtocol, day: Day?) -> Mistake? {
        let line = line.trimmed
        guard line.hasPrefix("- ") || line.hasPrefix("* "),
              let (left, right) = cut(line.dropFirst(2), at: ["→", "->"]) else { return nil }
        // The fix ends at the dash; the explanation and its tags follow.
        let (fixPart, explanation) = cut(right, at: [" — ", " – ", " -- ", "—"]) ?? (right, "")
        guard let original = quoted(left), let fix = quoted(fixPart) else { return nil }
        let words = explanation.utf8.split(separator: UInt8(ascii: " ")).map { Substring($0) }
        let isTag = { (word: Substring) in word.utf8.first == UInt8(ascii: "#") && word.utf8.count > 1 }
        return Mistake(day: day, original: original, fix: fix,
                       explanation: words.filter { !isTag($0) }.joined(separator: " ").trimmed,
                       categories: words.filter(isTag).map { String($0.dropFirst()) })
    }

    /// The text before and after the first of `separators` that is found.
    private static func cut(_ s: Substring, at separators: [String]) -> (Substring, Substring)? {
        for separator in separators {
            // `utf8.firstRange(of:)` does the same, but 50 times slower.
            var from = s.startIndex
            while let i = s.utf8[from...].firstIndex(of: separator.utf8.first!) {
                if s.utf8[i...].starts(with: separator.utf8) {
                    return (s[..<i], s[s.utf8.index(i, offsetBy: separator.utf8.count)...])
                }
                from = s.utf8.index(after: i)
            }
        }
        return nil
    }

    /// The text inside the first pair of backticks, or all of it without Markdown; nil when that is empty.
    private static func quoted(_ s: Substring) -> String? {
        let parts = s.utf8.split(separator: UInt8(ascii: "`"), maxSplits: 2, omittingEmptySubsequences: false)
        let code = parts.count == 3 ? Substring(parts[1]).trimmed : ""
        let text = code.isEmpty ? Markdown.strip(String(s)) : code
        return text.isEmpty ? nil : text
    }
}
