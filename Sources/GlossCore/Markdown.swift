import Foundation

extension StringProtocol {
    /// Without the white space around it.
    var trimmed: String {
        guard let start = firstIndex(where: { !$0.isWhitespace }),
              let end = lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(self[start...end])
    }
}

/// Small helpers for the subset of Markdown that appears in the vault notes. Every marker is ASCII, so the
/// scans look at UTF-8 bytes, which is many times faster than going character by character.
public enum Markdown {
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\([^)]*\)"#)
    private static let emphasis = try! NSRegularExpression(pattern: #"(?<![\w*])[*_]([^*_\s][^*_]*?)[*_](?![\w*])"#)

    /// Removes emphasis markers, code ticks, strike-through, links and HTML line breaks.
    public static func strip(_ text: String) -> String {
        var s = text
        // Most cells have no marker at all, so look for its first byte before the slow replacing.
        func has(_ byte: Unicode.Scalar) -> Bool { s.utf8.contains(UInt8(ascii: byte)) }
        func replace(_ marker: String, with plain: String = "") {
            if s.utf8.contains(marker.utf8.first!) { s = s.replacingOccurrences(of: marker, with: plain) }
        }
        func unwrap(_ pattern: NSRegularExpression) {
            s = pattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
        }
        for lineBreak in ["<br>", "<br/>", "<br />"] { replace(lineBreak, with: " ") }
        replace("\\|", with: "|")
        if has("[") { unwrap(link) }
        for marker in ["**", "__", "~~", "`"] { replace(marker) }
        if has("*") || has("_") { unwrap(emphasis) }
        return collapseWhitespace(s)
    }

    /// Trims the text and makes every run of white space one space.
    public static func collapseWhitespace(_ text: String) -> String {
        // The usual text needs no change. These bytes start or make up every other kind of white space.
        var last = UInt8(ascii: " ")
        let isClean = text.utf8.allSatisfy { byte in
            defer { last = byte }
            return byte > 0x1F && ![0xC2, 0xE1, 0xE2].contains(byte) && !(byte == last && (byte == 0x20 || byte == 0x80))
        }
        if isClean, last != UInt8(ascii: " ") { return text }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func lines(_ text: String) -> [Substring] {
        text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Substring($0) }
    }

    /// The ranges between the pipes of a table row; empty when the line is not one.
    /// Escaped pipes (`\|`) and pipes inside backticks stay in a cell.
    static func cellRanges(_ line: some StringProtocol) -> [Range<String.Index>] {
        guard let first = line.firstIndex(where: { !$0.isWhitespace }), line[first] == "|" else { return [] }
        var ranges: [Range<String.Index>] = []
        var cellStart = line.index(after: first)
        var escaped = false, inCode = false
        for i in line.utf8[cellStart...].indices {
            let byte = line.utf8[i]
            if escaped {
                escaped = false
            } else if byte == UInt8(ascii: "\\") {
                escaped = true
            } else if byte == UInt8(ascii: "`") {
                inCode.toggle()
            } else if byte == UInt8(ascii: "|"), !inCode {
                ranges.append(cellStart..<i)
                cellStart = line.utf8.index(after: i)
            }
        }
        if !line[cellStart...].allSatisfy(\.isWhitespace) { ranges.append(cellStart..<line.endIndex) }
        return ranges
    }

    /// The cells of one table row. Returns nil when the line is not a table row.
    static func tableCells(_ line: some StringProtocol) -> [String]? {
        let ranges = cellRanges(line)
        guard !ranges.isEmpty else { return line.trimmed == "|" ? [] : nil }
        return ranges.map { range in
            let cell = line[range].trimmed
            return cell.utf8.contains(UInt8(ascii: "\\")) ? cell.replacingOccurrences(of: "\\|", with: "|") : cell
        }
    }

    /// True for the `|---|:---:|` line under a table header.
    static func isSeparatorRow(_ cells: [String]) -> Bool {
        !cells.isEmpty && cells.allSatisfy { cell in
            cell.contains("-") && cell.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    static func isRow(_ line: some StringProtocol) -> Bool { line.first { !$0.isWhitespace } == "|" }

    /// True when the first cell of the row is this word (lower case).
    static func isRow(_ line: String, for word: String) -> Bool {
        VocabParser.cleanAnswer(tableCells(line)?.first ?? "").lowercased() == word
    }

    static func escape(_ s: String) -> String {
        collapseWhitespace(s).replacingOccurrences(of: "|", with: "\\|")
    }

    /// Adds a row after the line `last`, with the same line ending.
    static func insertRow(_ cells: [String], after last: Int, in lines: inout [String]) {
        let ending = lines[last].hasSuffix("\r") ? "\r" : ""
        lines.insert("| \(cells.map(escape).joined(separator: " | ")) |\(ending)", at: last + 1)
    }

    /// The lines under the first heading that starts with `prefix` (e.g. `## 拼字`), up to the next level-1
    /// or level-2 heading.
    static func section(_ prefix: String, in lines: [some StringProtocol]) -> Range<Int>? {
        guard let heading = lines.firstIndex(where: { $0.trimmed.hasPrefix(prefix) }) else { return nil }
        let end = lines[(heading + 1)...].firstIndex {
            let t = $0.trimmed
            return t.hasPrefix("## ") || t.hasPrefix("# ") || t == "##"
        }
        return heading + 1..<(end ?? lines.count)
    }

    /// The tables between two lines: each run of consecutive table rows, header included.
    static func tables(in range: Range<Int>, of lines: [some StringProtocol]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        for i in range where isRow(lines[i]) {
            if let last = runs.last, last.upperBound == i {
                runs[runs.count - 1] = last.lowerBound..<i + 1
            } else {
                runs.append(i..<i + 1)
            }
        }
        return runs
    }
}
