import Foundation

/// A word added by hand in Gloss (the "Add Word" page).
public struct NewWord: Codable, Equatable, Sendable {
    public var word: String
    public var meaning: String
    public var example: String
    public var added: Date

    public init(word: String, meaning: String, example: String = "", added: Date = Date()) {
        self.word = word
        self.meaning = meaning
        self.example = example
        self.added = added
    }

    public var entry: VocabEntry {
        VocabEntry(word: word, meaning: meaning, hint: example, count: 1, deck: .asked)
    }
}

/// Words added in Gloss while it may not write to the vault.
public struct NewWordStore: JSONStore {
    public static let fileName = "words.json"
    public static let empty: [NewWord] = []
    public let url: URL
    public init(url: URL) { self.url = url }

    /// Adds the word, or updates its meaning and example when it is already there (any case).
    public func add(_ new: NewWord) throws {
        var all = load()
        if let i = all.firstIndex(where: { $0.word.lowercased() == new.word.lowercased() }) {
            all[i].meaning = new.meaning
            all[i].example = new.example
        } else {
            all.append(new)
        }
        try save(all)
    }
}

/// The JSON `claude -p` returns when looking up a new word.
public struct WordLookup: Codable, Equatable, Sendable {
    public var word: String
    public var meaning_zh: String
    public var example: String

    public static func prompt(for word: String) -> String {
        """
        A Chinese-speaking software engineer met an English word they don't know: "\(word)".
        Reply with ONLY one JSON object and nothing else (no Markdown fences):
        {"word": "...", "meaning_zh": "...", "example": "..."}
        - word: the correct spelling (fix it if it is misspelled; keep the base form).
        - meaning_zh: a short meaning in Traditional Chinese (several meanings separated by 、).
        - example: one short, natural English sentence using the word, about everyday or engineering work.
        """
    }

    public static func parse(_ output: String) throws -> WordLookup { try ClaudeReply.decode(output) }
}
