import Combine
import Foundation
import GlossCore

/// A setting saved in UserDefaults under `key`; the value given in code is the default.
/// Not for optional values: a missing one would look like a saved nil.
@propertyWrapper
struct Saved<Value: Codable> {
    private let key: String
    private let standard: Value

    init(wrappedValue: Value, _ key: String) {
        self.key = key
        standard = wrappedValue
    }

    static subscript(_enclosingInstance settings: AppSettings, wrapped _: ReferenceWritableKeyPath<AppSettings, Value>,
                     storage storage: ReferenceWritableKeyPath<AppSettings, Saved>) -> Value {
        get { settings.value(for: settings[keyPath: storage].key) ?? settings[keyPath: storage].standard }
        set { settings.save(newValue, for: settings[keyPath: storage].key) }
    }

    @available(*, unavailable, message: "@Saved works only in AppSettings")
    var wrappedValue: Value { get { fatalError() } set { fatalError() } }
}

/// User settings, saved in UserDefaults. The defaults are listed in MECHANICS.md.
final class AppSettings: ObservableObject {
    @Saved("vaultPath") var vaultPath = Vault.defaultPath
    @Saved("deck.spelling") var spellingDeck = true
    @Saved("deck.usage") var usageDeck = false
    /// New words: `## 問過的字` and words added in Gloss.
    @Saved("deck.asked") var askedDeck = true
    @Saved("newPerDay") var newPerDay = 10
    /// After a wrong answer, type the right spelling this many times (0 turns it off).
    @Saved("copyReps") var copyReps = CopyDrill.defaultReps

    /// Claude model for Fix My English and word look-ups: "haiku" (fastest) or "sonnet".
    @Saved("claude.model") var claudeModel = "haiku"
    /// Keep one Claude started and waiting, so answers come in about 2 s.
    @Saved("claude.keepReady") var keepClaudeReady = true
    /// Append Fix My English mistakes to 錯誤紀錄 and update 單字.md.
    @Saved("fix.saveToVault") var saveFixMistakes = false

    @Saved("nudge.on") var nudgesOn = true
    @Saved("nudge.minutes") var nudgeMinutes = 60
    @Saved("quiet.start") var quietStart = QuietHours.default.start
    @Saved("quiet.end") var quietEnd = QuietHours.default.end

    @Saved("speak.onAnswer") var speakOnAnswer = true
    @Saved("speak.onShow") var speakOnShow = false
    /// The voice id chosen in Settings; empty means "the most natural one installed".
    @Saved("speak.voice") var speakVoice = ""

    @Saved("hotKey") var hotKey = HotKeyCombo.default
    @Saved("openHotKey") var openHotKey = HotKeyCombo.openDefault
    @Saved("welcomeDone") var welcomeDone = false
    /// While the Gloss window is open, show Gloss in the Dock and in ⌘Tab.
    @Saved("dockWhileOpen") var dockWhileOpen = true

    private let defaults: UserDefaults
    /// The values read or set so far.
    private var values: [String: Any] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Pronouncer.chosenVoice = speakVoice
    }

    var decks: Set<Deck> {
        Set([spellingDeck ? .spelling : nil, usageDeck ? .usage : nil, askedDeck ? .asked : nil].compactMap { $0 })
    }

    /// Not `@Saved`: a reminder is not a settings change, which would start the quiz again.
    var lastNudge: Date? {
        get { defaults.object(forKey: "nudge.last") as? Date }
        set { defaults.set(newValue, forKey: "nudge.last") }
    }

    var quietHours: QuietHours { QuietHours(start: quietStart, end: quietEnd) }

    /// The setting now, and again after each change.
    func changes<Value: Equatable>(of setting: KeyPath<AppSettings, Value>) -> some Publisher<Value, Never> {
        objectWillChange.receive(on: DispatchQueue.main).prepend(())
            .compactMap { [weak self] in self?[keyPath: setting] }
            .removeDuplicates()
    }

    fileprivate func value<Value: Codable>(for key: String) -> Value? {
        if let value = values[key] as? Value { return value }
        let saved = defaults.object(forKey: key)
        let value = saved as? Value ?? (saved as? Data).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
        values[key] = value
        return value
    }

    /// Text, numbers and switches are saved as they are, everything else as JSON.
    fileprivate func save<Value: Codable>(_ value: Value, for key: String) {
        objectWillChange.send()
        values[key] = value
        defaults.set(PropertyListSerialization.propertyList(value, isValidFor: .binary) ? value : try? JSONEncoder().encode(value),
                     forKey: key)
        Pronouncer.chosenVoice = speakVoice
    }
}
