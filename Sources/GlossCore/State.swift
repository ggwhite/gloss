import Foundation

/// Quiz results for one day.
public struct DailyStats: Codable, Equatable, Sendable {
    /// Scheduled reviews answered (these count for accuracy).
    public var answered: Int = 0
    public var correct: Int = 0
    public var newIntroduced: Int = 0
    /// Extra practice answered; it never changes the schedule or the accuracy.
    public var practiced: Int = 0
    public var practiceCorrect: Int = 0
    /// New cards added on top of the daily limit ("Learn 10 more").
    public var extraNew: Int = 0

    public init(answered: Int = 0, correct: Int = 0, newIntroduced: Int = 0,
                practiced: Int = 0, practiceCorrect: Int = 0, extraNew: Int = 0) {
        self.answered = answered
        self.correct = correct
        self.newIntroduced = newIntroduced
        self.practiced = practiced
        self.practiceCorrect = practiceCorrect
        self.extraNew = extraNew
    }

    /// Older state files have only the first three fields; the rest default to 0.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys) throws -> Int { try c.decodeIfPresent(Int.self, forKey: key) ?? 0 }
        self.init(answered: try number(.answered), correct: try number(.correct), newIntroduced: try number(.newIntroduced),
                  practiced: try number(.practiced), practiceCorrect: try number(.practiceCorrect), extraNew: try number(.extraNew))
    }
}

/// Everything saved in `state.json`. Cards are keyed by the correct spelling.
public struct GlossState: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var cards: [String: CardState] = [:]
    public var daily: [String: DailyStats] = [:]
    public init() {}

    public func stats(for day: Day) -> DailyStats { daily[day.iso] ?? DailyStats() }
}

/// A JSON file in `~/Library/Application Support/Gloss`.
public protocol JSONStore: Sendable {
    associatedtype Value: Codable
    static var fileName: String { get }
    /// What `load` gives when there is no file, or it cannot be read.
    static var empty: Value { get }
    var url: URL { get }
    init(url: URL)
}

extension JSONStore {
    /// The store in Gloss's own folder.
    public static var standard: Self {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return Self(url: base.appendingPathComponent("Gloss", isDirectory: true).appendingPathComponent(fileName))
    }

    public func load() -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Value.self, from: Data(contentsOf: url))) ?? Self.empty
    }

    public func save(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

/// The saved progress.
public struct StateStore: JSONStore {
    public static let fileName = "state.json"
    public static let empty = GlossState()
    public let url: URL
    public init(url: URL) { self.url = url }
}
