import Foundation

/// Everything read from the vault.
public struct VaultSnapshot: Equatable, Sendable {
    public var decks: [Deck: [VocabEntry]] = [:]
    public var mistakes: [Mistake] = []
    public var problems: [String] = []
    public init() {}

    /// The cards of the decks that are on. A word in several decks is quizzed once (spelling first),
    /// because progress is kept per word.
    public func entries(for decks: Set<Deck>) -> [VocabEntry] {
        var seen = Set<String>()
        return Deck.allCases.filter(decks.contains).flatMap { self.decks[$0] ?? [] }
            .filter { seen.insert($0.word.lowercased()).inserted }
    }

    /// The cards to quiz: `entries(for:)` without the rows that are not one word or phrase.
    public func quizCards(for decks: Set<Deck>) -> [VocabEntry] {
        entries(for: decks).filter(\.isQuizzable)
    }
}

public enum Vault {
    public static let defaultPath = "~/ob/英文"
    public static let vocabFile = "單字.md"
    public static let mistakesFolder = "錯誤紀錄"

    /// Expands `~` and follows symlinks.
    public static func resolve(_ path: String) -> URL {
        let expanded = (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).resolvingSymlinksInPath()
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    public static func load(path: String) -> VaultSnapshot {
        VaultReader().read(path: path, force: true)!
    }

    /// When a file was last changed, and its size.
    struct Stamp: Equatable, Sendable {
        var seconds: Int, nanoseconds: Int, size: Int64
    }

    /// The files Gloss reads, with their stamps: this changes when any of them changes.
    static func fingerprint(path: String) -> [String: Stamp] {
        let root = resolve(path)
        let folder = root.appendingPathComponent(mistakesFolder).resolvingSymlinksInPath().path
        let notes = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".md") }
        let files = [root.appendingPathComponent(vocabFile).path] + notes.map { "\(folder)/\($0)" }
        let stamps: [(String, Stamp)] = files.compactMap { file in
            var s = stat()
            guard stat(file, &s) == 0 else { return nil }
            return (file, Stamp(seconds: s.st_mtimespec.tv_sec, nanoseconds: s.st_mtimespec.tv_nsec, size: s.st_size))
        }
        // 單字.md is listed twice when 錯誤紀錄 is a link to the vault itself.
        return Dictionary(stamps) { first, _ in first }
    }
}

/// Reads the vault, and after that only the files that changed.
public final class VaultReader {
    /// What one file holds: 單字.md fills `decks`, a daily note fills `mistakes`.
    private struct Note {
        var decks: [Deck: [VocabEntry]] = [:]
        var mistakes: [Mistake] = []
    }

    private var stamps: [String: Vault.Stamp]?
    private var notes: [String: Note] = [:]

    public init() {}

    /// Everything in the vault, or nil when nothing changed since the last read (always the vault with `force`).
    public func read(path: String, force: Bool = false) -> VaultSnapshot? {
        let old = stamps ?? [:], new = Vault.fingerprint(path: path)
        guard force || new != stamps else { return nil }
        stamps = new
        notes = notes.filter { new[$0.key] == old[$0.key] }

        let changed = new.keys.filter { notes[$0] == nil }
        var parsed = [Note?](repeating: nil, count: changed.count)
        parsed.withUnsafeMutableBufferPointer { slots in
            nonisolated(unsafe) let slots = slots
            DispatchQueue.concurrentPerform(iterations: changed.count) { slots[$0] = Self.parse(changed[$0]) }
        }
        for (file, note) in zip(changed, parsed) { notes[file] = note }

        var snap = VaultSnapshot()
        let root = Vault.resolve(path)
        guard Vault.isFolder(root) else {
            snap.problems.append("Vault folder not found: \(root.path)")
            return snap
        }
        if let vocab = notes[root.appendingPathComponent(Vault.vocabFile).path] {
            snap.decks = vocab.decks
            if vocab.decks[.spelling, default: []].isEmpty {
                snap.problems.append("No table found under “## 拼字” in \(Vault.vocabFile).")
            }
        } else {
            snap.problems.append("Could not read \(Vault.vocabFile).")
        }
        snap.mistakes = notes.sorted { $0.key < $1.key }.flatMap(\.value.mistakes)
        return snap
    }

    /// Reads and parses one UTF-8 file. When iCloud has not downloaded it yet, asks for a download.
    private static func parse(_ file: String) -> Note? {
        guard let data = FileManager.default.contents(atPath: file) else {
            try? FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: file))
            return nil
        }
        let text = String(decoding: data, as: UTF8.self)
        let name = (file as NSString).lastPathComponent
        if name == Vault.vocabFile { return Note(decks: VocabParser.parse(text)) }
        guard let day = MistakeParser.day(fromFileName: name) else { return Note() }
        return Note(mistakes: MistakeParser.parse(text, day: day))
    }
}

/// Made-up words used by the screenshot, the self-test and the README. Not from any real vault.
public enum DemoDeck {
    public static let markdown = """
    # Demo

    ## 拼字（demo）

    | 正確拼法 | 你打的 | 中文 | 記法 | 次數 |
    |---|---|---|---|---|
    | flumbrance | flumberance | 容量 | **flum** + brance，中間沒有 e | 4 |
    | quintavel | quintivel | 閃爍 | quint + **a** + vel | 3 |
    | zorbitude | zorbitute | 耐心 | 結尾是 `-tude` | 2 |
    | plexander | plexender | 承諾 | plex + **and** + er | 1 |
    | snarvelous | snarvelus | 熱鬧的 | 跟 marvelous 一樣有 o | 1 |

    ## 用字（demo）

    | 該用 | 你用的 | 中文 | 差別 | 次數 |
    |---|---|---|---|---|
    | glintwise | glintly | 順便 | glintwise 是副詞 | 1 |
    """

    public static let mistakes = """
    - `a flumbrance` → `the flumbrance` — 特定的那個 #冠詞
    - `quintivel` → `quintavel` — 中間是 a #拼字
    - `he go` → `he goes` — 第三人稱單數 #動詞形式
    """

    public static var snapshot: VaultSnapshot {
        var s = VaultSnapshot()
        s.decks = VocabParser.parse(markdown)
        s.mistakes = MistakeParser.parse(mistakes, day: nil)
        return s
    }
}
