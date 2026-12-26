import Foundation

public enum Deck: String, Codable, CaseIterable, Identifiable, Sendable {
    case spelling
    case usage
    /// New words you looked up: the `## 問過的字` table (| 字 | 中文 | 例句 |) plus words added in Gloss.
    case asked

    public var id: String { rawValue }
    public var headingPrefix: String {
        switch self {
        case .spelling: return "## 拼字"
        case .usage: return "## 用字"
        case .asked: return "## 問過的字"
        }
    }
    public var title: String {
        switch self {
        case .spelling: return "Spelling (拼字)"
        case .usage: return "Word choice (用字)"
        case .asked: return "New words (問過的字)"
        }
    }
}

/// One row of a vocabulary table: `| 正確拼法 | 你打的 | 中文 | 記法 | 次數 |`.
public struct VocabEntry: Equatable, Hashable, Codable, Identifiable, Sendable {
    /// The correct spelling, Markdown removed. This is the answer and the state key.
    public var word: String
    /// What was typed by mistake (may contain `?`).
    public var typed = ""
    /// Chinese meaning.
    public var meaning = ""
    /// Memory hint.
    public var hint = ""
    /// How many times this mistake happened.
    public var count = 1
    public var deck = Deck.spelling

    public var id: String { word }

    /// False for a row that is not one word or phrase to type: a comparison (`consequence vs result`),
    /// alternatives (`active / operating`) or a pattern with a gap (`get ... ready`).
    /// The Words page still lists these rows; the quiz skips them.
    public var isQuizzable: Bool {
        let w = " \(word.lowercased()) "
        return !["/", "／", " vs ", " vs. ", "…", "..."].contains { w.contains($0) }
    }
}

public enum VocabParser {
    /// Parses every deck in `單字.md`. A missing section gives an empty list.
    public static func parse(_ text: String) -> [Deck: [VocabEntry]] {
        let lines = Markdown.lines(text)
        return Dictionary(uniqueKeysWithValues: Deck.allCases.map { ($0, parse(lines, deck: $0)) })
    }

    static func parse(_ text: String, deck: Deck) -> [VocabEntry] { parse(text)[deck]! }

    private static func parse(_ lines: [Substring], deck: Deck) -> [VocabEntry] {
        var entries: [VocabEntry] = []
        var seen: [String: Int] = [:]
        var sawHeader = false
        for line in lines[Markdown.section(deck.headingPrefix, in: lines) ?? 0..<0] {
            guard let cells = Markdown.tableCells(line) else {
                // A blank line or text ends one table; a later table in the section starts with a header again.
                if !line.allSatisfy(\.isWhitespace) { sawHeader = false }
                continue
            }
            if Markdown.isSeparatorRow(cells) { continue }
            if !sawHeader { sawHeader = true; continue } // header row
            guard let entry = entry(from: cells, deck: deck) else { continue }
            let key = entry.word.lowercased()
            if let i = seen[key] {
                entries[i].count = max(entries[i].count, entry.count)
            } else {
                seen[key] = entries.count
                entries.append(entry)
            }
        }
        return entries
    }

    private static func entry(from cells: [String], deck: Deck) -> VocabEntry? {
        func cell(_ i: Int) -> String { i < cells.count ? Markdown.strip(cells[i]) : "" }
        let word = cleanAnswer(cells.first ?? "")
        guard !word.isEmpty else { return nil }
        // | 字 | 中文 | 例句 |: the example sentence is the hint shown after a mistake.
        if deck == .asked { return VocabEntry(word: word, meaning: cell(1), hint: cell(2), deck: deck) }
        return VocabEntry(word: word, typed: cell(1), meaning: cell(2), hint: cell(3), count: parseCount(cell(4)), deck: deck)
    }

    /// The answer cell: Markdown removed, question marks dropped, and every `(…)` part dropped:
    /// `material(s)` is `material`, `aim (for)` is `aim`. Parentheses hold an optional ending or context,
    /// never letters to type.
    public static func cleanAnswer(_ raw: String) -> String {
        let text = Markdown.strip(raw)
        guard text.contains(where: { "?？(（".contains($0) }) else { return text }
        return Markdown.collapseWhitespace(text.filter { !"?？".contains($0) }
            .replacingOccurrences(of: #"[(（][^()（）]*[)）]"#, with: " ", options: .regularExpression))
    }

    /// The first run of digits in the cell, or 1 when there is none.
    static func parseCount(_ raw: String) -> Int {
        let digits = Markdown.strip(raw).drop { !$0.isNumber }.prefix(while: \.isNumber)
        return max(Int(digits) ?? 1, 1)
    }
}
