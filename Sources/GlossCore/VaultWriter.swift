import Foundation

/// What saving one Fix My English result to the vault did.
public struct VaultSaveReport: Equatable, Sendable {
    /// Lines appended to today's 錯誤紀錄 file.
    public var saved = 0
    /// Lines already in today's file (or twice in the same result), so not written again.
    public var duplicates = 0
    /// Mistakes left out: capitalization or punctuation only, or a category outside `MistakeCategory.known`.
    public var skipped = 0
    /// Rows of 單字.md that were changed or added.
    public var vocabChanged = 0
    public var warnings: [String] = []

    public init() {}

    /// The status line shown in the Fix My English panel.
    public var summary: String {
        var s: String
        if saved > 0 {
            s = "Saved \(saved) mistake\(saved == 1 ? "" : "s") to \(Vault.mistakesFolder)"
            if vocabChanged > 0 { s += " · updated \(vocabChanged) word\(vocabChanged == 1 ? "" : "s") in \(Vault.vocabFile)" }
        } else if duplicates > 0 {
            s = "Already saved to \(Vault.mistakesFolder)"
        } else {
            s = "Nothing to save to \(Vault.mistakesFolder)"
        }
        for w in warnings { s += " — \(w)" }
        return s
    }
}

/// One line of `錯誤紀錄/YYYY-MM-DD.md`, made from a Fix My English mistake.
public enum FixLog {
    /// ``- `original` → `fix` — 中文說明 #類別``, or nil when the mistake is not saved.
    public static func line(for item: FixResult.Item) -> String? {
        guard let category = category(of: item) else { return nil }
        let from = clean(item.from).replacingOccurrences(of: "`", with: "'")
        let to = clean(item.to).replacingOccurrences(of: "`", with: "'")
        guard !from.isEmpty, !to.isEmpty, !isCaseOrPunctuationOnly(from, to) else { return nil }
        let why = clean(item.why_zh)
        return "- `\(from)` → `\(to)` — \(why.isEmpty ? "" : why + " ")#\(category)"
    }

    /// The category without `#`, when it is one of `MistakeCategory.known`.
    public static func category(of item: FixResult.Item) -> String? {
        var c = item.category.trimmingCharacters(in: .whitespacesAndNewlines)
        while c.hasPrefix("#") { c.removeFirst() }
        return MistakeCategory.known.contains(c) ? c : nil
    }

    /// True when the two texts differ only in upper/lower case, punctuation or spacing (or not at all).
    /// Apostrophes are not punctuation here: `its` → `it's` is a real (#拼字) mistake. `’` counts as `'`.
    public static func isCaseOrPunctuationOnly(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String {
            let kept = s.lowercased().replacingOccurrences(of: "’", with: "'").unicodeScalars.filter {
                $0 == "'" || (!CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0))
            }
            return Markdown.collapseWhitespace(String(String.UnicodeScalarView(kept)))
        }
        return norm(a) == norm(b)
    }

    static func clean(_ s: String) -> String { Markdown.collapseWhitespace(s) }
}

/// Why a note was not changed.
struct NoteFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Edits the vocabulary tables of 單字.md line by line. Only the lines it targets change.
enum VocabEditor {
    struct Change {
        /// The correct spelling (正確拼法 / 該用).
        var word: String
        /// What was typed (你打的 / 你用的).
        var typed: String
        var meaning: String
        var hint: String
        var deck: Deck
    }

    /// Applies every change, or none: after a failure the text must not be written.
    static func apply(_ changes: [Change], to text: String) -> Result<String, Error> {
        Result {
            var lines = text.components(separatedBy: "\n")
            for change in changes { try apply(change, to: &lines) }
            return lines.joined(separator: "\n")
        }
    }

    private static func apply(_ change: Change, to lines: inout [String]) throws {
        let prefix = change.deck.headingPrefix
        guard let section = Markdown.section(prefix, in: lines) else {
            throw NoteFailure(message: "no “\(prefix)” heading in \(Vault.vocabFile)")
        }
        guard lines.filter({ $0.trimmed.hasPrefix(prefix) }).count == 1 else {
            throw NoteFailure(message: "more than one “\(prefix)” heading in \(Vault.vocabFile)")
        }
        let tables = Markdown.tables(in: section, of: lines)
        for table in tables {
            guard table.count >= 2, Markdown.tableCells(lines[table.lowerBound])?.count == 5,
                  Markdown.isSeparatorRow(Markdown.tableCells(lines[table.lowerBound + 1]) ?? []) else {
                throw NoteFailure(message: "the table under “\(prefix)” does not have the 5 expected columns")
            }
        }
        guard !tables.isEmpty else { throw NoteFailure(message: "no table under “\(prefix)” in \(Vault.vocabFile)") }

        let key = VocabParser.cleanAnswer(change.word).lowercased()
        guard !key.isEmpty else { throw NoteFailure(message: "empty word") }
        let matches = tables.flatMap { $0.dropFirst(2) }.filter { Markdown.isRow(lines[$0], for: key) }
        if matches.count > 1 {
            throw NoteFailure(message: "“\(change.word)” is in more than one row under “\(prefix)”")
        }
        if let row = matches.first {
            guard Markdown.cellRanges(lines[row]).count >= 5 else {
                throw NoteFailure(message: "could not read the row for “\(change.word)” under “\(prefix)”")
            }
            countMistake(in: &lines[row], typed: change.typed, word: change.word)
        } else if tables.count == 1 {
            Markdown.insertRow([change.word, change.typed, change.meaning, change.hint, "1"], after: tables[0].upperBound - 1, in: &lines)
        } else {
            throw NoteFailure(message: "more than one table under “\(prefix)”, not sure where to add “\(change.word)”")
        }
    }

    /// Adds 1 to 次數 and adds `typed` to 你打的 when it is not listed yet.
    private static func countMistake(in row: inout String, typed: String, word: String) {
        editCell(4, in: &row) { old in
            let digits = old.drop { !$0.isNumber }.prefix(while: \.isNumber)
            guard !digits.isEmpty else { return "2" } // an empty count is 1
            return old.replacingCharacters(in: digits.startIndex..<digits.endIndex, with: String(max(Int(digits) ?? 1, 1) + 1))
        }
        let typed = Markdown.collapseWhitespace(typed)
        guard !typed.isEmpty, typed.lowercased() != Markdown.collapseWhitespace(word).lowercased() else { return }
        editCell(1, in: &row) { old in
            let listed = Markdown.strip(old).split { ",，、/".contains($0) }.map { $0.trimmed.lowercased() }
            if listed.contains(typed.lowercased()) { return old }
            return (old.isEmpty ? "" : old + ", ") + Markdown.escape(typed)
        }
    }

    /// Changes the text of a cell, keeping the spaces around it (an empty cell gets one space each side).
    private static func editCell(_ index: Int, in row: inout String, _ edit: (String) -> String) {
        let cell = Markdown.cellRanges(row)[index]
        let old = row[cell].trimmed
        if let text = row.range(of: old, options: .literal, range: cell) {
            row.replaceSubrange(text, with: edit(old))
        } else {
            row.replaceSubrange(cell, with: " \(edit(old)) ")
        }
    }
}

/// Adds a row to the `## 問過的字` table of 單字.md (| 字 | 中文 | 例句 |). Anything unexpected about the
/// table (missing, other columns) refuses the change, so the note is never written in a wrong shape.
public enum AskedTable {
    public enum Failure: LocalizedError, Equatable {
        case noSection
        case unexpectedColumns([String])
        case alreadyThere

        public var errorDescription: String? {
            switch self {
            case .noSection: "\(Vault.vocabFile) has no “## 問過的字” table"
            case .unexpectedColumns(let columns): "The “## 問過的字” table has other columns (\(columns.joined(separator: " | ")))"
            case .alreadyThere: "The word is already in ## 問過的字"
            }
        }
    }

    static let columns = ["字", "中文", "例句"]

    static func add(word: String, meaning: String, example: String, to text: String) -> Result<String, Failure> {
        var lines = text.components(separatedBy: "\n")
        guard let section = Markdown.section(Deck.asked.headingPrefix, in: lines),
              let table = Markdown.tables(in: section, of: lines).first, table.count >= 2,
              !lines[section.lowerBound..<table.lowerBound].contains(where: { $0.trimmed.hasPrefix("#") }) else {
            return .failure(.noSection)
        }
        let header = Markdown.tableCells(lines[table.lowerBound]) ?? []
        guard header == columns else { return .failure(.unexpectedColumns(header)) }
        let key = word.trimmed.lowercased()
        guard !lines[table].dropFirst(2).contains(where: { Markdown.isRow($0, for: key) }) else { return .failure(.alreadyThere) }
        Markdown.insertRow([word, meaning, example], after: table.upperBound - 1, in: &lines)
        return .success(lines.joined(separator: "\n"))
    }
}

/// Writes Fix My English mistakes and new words into the vault (only when the setting is on).
/// 錯誤紀錄 is append-only; 單字.md is changed line by line and replaced atomically.
public enum VaultWriter {
    /// Adds a new word to 單字.md.
    public static func add(_ new: NewWord, root: URL) throws {
        let url = root.appendingPathComponent(Vault.vocabFile)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw NoteFailure(message: "Couldn't read \(Vault.vocabFile)")
        }
        let updated = try AskedTable.add(word: new.word, meaning: new.meaning, example: new.example, to: text).get()
        do {
            try updated.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw NoteFailure(message: "Couldn't write \(Vault.vocabFile) (\(error.localizedDescription))")
        }
    }

    @discardableResult
    public static func save(_ result: FixResult, root: URL, day: Day) -> VaultSaveReport {
        var report = VaultSaveReport()
        guard Vault.isFolder(root) else {
            report.warnings.append("vault folder not found: \(root.path)")
            return report
        }
        let folder = root.appendingPathComponent(Vault.mistakesFolder).resolvingSymlinksInPath()
        let logURL = folder.appendingPathComponent("\(day.iso).md")

        let existing = (try? Data(contentsOf: logURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        var present = Set(existing.components(separatedBy: "\n").map(\.trimmed))
        var fresh: [(item: FixResult.Item, line: String)] = []
        for item in result.mistakes {
            guard let line = FixLog.line(for: item) else { report.skipped += 1; continue }
            guard present.insert(line).inserted else { report.duplicates += 1; continue }
            fresh.append((item, line))
        }
        guard !fresh.isEmpty else { return report }

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try append(fresh.map(\.line), to: logURL)
            report.saved = fresh.count
        } catch {
            report.warnings.append("could not write \(Vault.mistakesFolder)/\(logURL.lastPathComponent): \(error.localizedDescription)")
            return report
        }

        // Only mistakes written just now touch 單字.md, so the same result never counts twice.
        let changes = fresh.map(\.item).filter { !$0.proper_noun }.compactMap { item -> VocabEditor.Change? in
            guard let deck: Deck = ["拼字": .spelling, "用字": .usage][FixLog.category(of: item)] else { return nil }
            return VocabEditor.Change(word: FixLog.clean(item.to), typed: FixLog.clean(item.from),
                                      meaning: item.meaning, hint: item.hint, deck: deck)
        }
        do {
            if !changes.isEmpty { try update(root.appendingPathComponent(Vault.vocabFile).resolvingSymlinksInPath(), with: changes) }
            report.vocabChanged = changes.count
        } catch {
            report.warnings.append("\(Vault.vocabFile) not changed: \(error.localizedDescription)")
        }
        return report
    }

    /// Reads 單字.md right before changing it, then puts the new version in its place.
    private static func update(_ url: URL, with changes: [VocabEditor.Change]) throws {
        guard let data = try? Data(contentsOf: url) else { throw NoteFailure(message: "could not read it") }
        // `String(data:encoding:)` would drop a byte order mark, and the file would lose it.
        let text = String(decoding: data, as: UTF8.self)
        guard Data(text.utf8) == data else { throw NoteFailure(message: "it is not valid UTF-8") }
        let updated = try VocabEditor.apply(changes, to: text).get()
        if updated != text { try replaceAtomically(url, with: Data(updated.utf8)) }
    }

    /// Opens the file with O_APPEND (creating it if missing), so every write lands at the true end even when
    /// another program appends at the same time. Adds a newline first when the file does not end with one.
    /// Never truncates.
    static func append(_ lines: [String], to url: URL) throws {
        let fd = open(url.path, O_RDWR | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var out = Data()
        let end = try handle.seekToEnd()
        if end > 0 {
            // Reads go through the offset; writes always go to the end because of O_APPEND.
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { out.append(0x0A) }
        }
        out.append(Data((lines.joined(separator: "\n") + "\n").utf8))
        try handle.write(contentsOf: out)
    }

    /// Writes a temp file in the same folder, then renames it over the target.
    static func replaceAtomically(_ url: URL, with data: Data) throws {
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).gloss-\(UUID().uuidString).tmp")
        try data.write(to: tmp)
        if rename(tmp.path, url.path) != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
