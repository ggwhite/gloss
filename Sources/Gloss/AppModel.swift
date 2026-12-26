import Combine
import Foundation
import GlossCore

/// The app's state: the vault, the saved progress and the running quiz.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case asking
        case correct(VocabEntry)
        case wrong(AnswerOutcome)
        case done
    }

    @Published private(set) var snapshot = VaultSnapshot() { didSet { cards = nil; cache = [:] } }
    @Published private(set) var state: GlossState { didSet { cache = [:] } }
    @Published private(set) var dueCount = 0
    @Published private(set) var current: VocabEntry?
    @Published var phase: Phase = .asking
    @Published var answer = "" {
        didSet {
            // Typing during the green-check pause starts the next card at once, keeping what was typed.
            if case .correct = phase, !answer.isEmpty, oldValue.isEmpty { next(keepAnswer: true) }
        }
    }
    @Published private(set) var sessionRemaining = 0
    /// The menu shows the overview, or the quiz after "Start Quiz".
    @Published var showingQuiz = false
    /// Changes each time a new card is put in front (drives the card's slide-in).
    @Published private(set) var cardSerial = 0
    /// Set during extra practice (nil for the scheduled reviews).
    @Published private(set) var practiceKind: PracticeKind?
    /// After a wrong answer: the right spelling to type `settings.copyReps` times (nil when off or skipped).
    @Published private(set) var drill: CopyDrill?
    /// Goes up on each copy with a mistake (the card shakes).
    @Published private(set) var drillMisses = 0
    @Published private(set) var notes: [String: WordNote] = [:] { didSet { cache = [:] } }
    /// The "Fill missing examples" job while it runs.
    @Published private(set) var exampleJob: ExampleJob?
    @Published private(set) var exampleError: String?

    struct ExampleJob: Equatable {
        var done = 0
        var total: Int
    }

    /// How long the green check stays before the next card (seconds). See MECHANICS.md.
    static let correctPause: Double = 0.7
    /// How long "Got it" shows after the last copy before the next card. See MECHANICS.md.
    static let drillDonePause: Double = 0.6
    /// Claude questions running at once while filling examples. See MECHANICS.md.
    static let exampleParallel = 3

    let settings: AppSettings
    let now: () -> Date
    let calendar = Calendar.current
    /// nil keeps progress in memory only (screenshot and self-test).
    private let store: StateStore?
    /// Words added by hand while Gloss may not write to the vault (nil: none kept).
    private let wordStore: NewWordStore?
    /// Meanings and examples Claude wrote for words whose table has no example column (nil: none kept).
    private let noteStore: WordNoteStore?
    /// Fixed vault content (demo); nil reads the vault folder from settings.
    private let fixedSnapshot: VaultSnapshot?
    private let vault = VaultReader()
    private var session: QuizSession?
    private var bag: Set<AnyCancellable> = []

    init(settings: AppSettings, store: StateStore?, fixedSnapshot: VaultSnapshot? = nil, initialState: GlossState? = nil,
         wordStore: NewWordStore? = nil, noteStore: WordNoteStore? = nil, now: @escaping () -> Date = Date.init) {
        self.settings = settings
        self.store = store
        self.wordStore = wordStore
        self.noteStore = noteStore
        self.fixedSnapshot = fixedSnapshot
        self.now = now
        state = initialState ?? store?.load() ?? GlossState()
        reloadVault(force: true)

        settings.objectWillChange
            .sink { [weak self] _ in self?.cards = nil; self?.cache = [:] }
            .store(in: &bag)
        settings.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.settingsChanged() }
            .store(in: &bag)
    }

    // MARK: Values worked out from the notes and the progress

    /// Kept until the notes, the progress, the settings or the day change: the screens ask for them on
    /// every drawing.
    private var cache: [String: Any] = [:]
    private var cacheDay: Day?

    private func cached<T>(_ key: String = #function, _ make: () -> T) -> T {
        if cacheDay != today { cache = [:]; cacheDay = today }
        if let value = cache[key] as? T { return value }
        let value = make()
        cache[key] = value
        return value
    }

    private var cards: [VocabEntry]?
    /// The cards of the decks that are on.
    var entries: [VocabEntry] {
        if cards == nil { cards = snapshot.quizCards(for: settings.decks) }
        return cards!
    }

    var scheduler: LeitnerScheduler { LeitnerScheduler(calendar: calendar) }
    var today: Day { Day(now(), calendar: calendar) }
    var resolvedVaultPath: String { Vault.resolve(settings.vaultPath).path }

    // MARK: Vault

    /// Reads the vault again when its files changed (or always with `force`).
    func reloadVault(force: Bool = false) {
        guard var read = fixedSnapshot ?? vault.read(path: settings.vaultPath, force: force) else { return }
        // The words kept in Gloss join the New words deck (a word already in the notes is kept once).
        let known = Set(read.decks[.asked, default: []].map { $0.word.lowercased() })
        read.decks[.asked, default: []] += (wordStore?.load() ?? []).map(\.entry).filter { !known.contains($0.word.lowercased()) }
        snapshot = read
        loadNotes()
        refreshDue()
        if session == nil || phase == .done { startSession() }
    }

    private var lastSource: (decks: Set<Deck>, path: String) = ([], "")
    private func settingsChanged() {
        objectWillChange.send()
        if lastSource != (settings.decks, settings.vaultPath) {
            lastSource = (settings.decks, settings.vaultPath)
            reloadVault(force: true)
            startSession()
        } else {
            refreshDue()
        }
    }

    // MARK: Due cards

    func dueCards() -> [VocabEntry] {
        let day = state.stats(for: today)
        let newLeft = max(settings.newPerDay + day.extraNew - day.newIntroduced, 0)
        return scheduler.dueCards(entries, states: state.cards, now: now(), newLimit: newLeft)
    }

    /// The due cards at the last refresh (every minute, and after each answer or change).
    private var due: [VocabEntry] = []

    func refreshDue() {
        due = dueCards()
        dueCount = due.count
    }

    /// The next moment a card becomes due, for the "all done" screen.
    var nextDue: Date? {
        let t = now(), today = today
        let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: t)!)
        return entries.compactMap { state.cards[$0.word] }
            .map { $0.lastCorrectDay == today ? max($0.due, tomorrow) : $0.due }
            .filter { $0 > t }.min()
    }

    // MARK: Quiz

    var sessionAnswered: Int { session?.answeredCount ?? 0 }
    var sessionCorrect: Int { session?.correctCount ?? 0 }
    var isPracticing: Bool { practiceKind != nil }

    /// Starts a new session with the cards due now.
    func startSession() { start(dueCards(), practice: nil) }

    /// Starts a practice round. Answers are checked and counted, but the schedule does not change.
    func startPractice(_ kind: PracticeKind) {
        practise(Practice.pick(kind, from: entries, states: state.cards, today: today, calendar: calendar), as: kind)
    }

    /// A practice round with just these words.
    func practise(_ words: [VocabEntry], as kind: PracticeKind = .today) {
        if !words.isEmpty { start(words, practice: kind) }
    }

    private func start(_ cards: [VocabEntry], practice: PracticeKind?) {
        practiceKind = practice
        session = QuizSession(cards: cards, state: state, scheduler: scheduler, practice: practice != nil, now: now)
        next()
    }

    /// Opens the quiz: keeps a running session, or starts one when the last one finished.
    func openQuiz() {
        reloadVault()
        if session?.isFinished ?? true { startSession() }
    }

    /// Checks the typed answer (Enter). In the wrong-answer view, Enter goes to the next card.
    func submit() {
        switch phase {
        case .asking: check()
        case .wrong: copyOrNext()
        case .correct: next()
        case .done: startSession()
        }
    }

    private func check() {
        guard let session, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let outcome = session.submit(answer) else { return }
        state = session.state
        save()
        refreshDue()
        if settings.speakOnAnswer { Pronouncer.shared.say(outcome.entry.word) }
        if outcome.correct {
            phase = .correct(outcome.entry)
            answer = "" // the field is free for the next card at once
            advance(after: Self.correctPause)
        } else {
            phase = .wrong(outcome)
            if settings.copyReps > 0 {
                drill = CopyDrill(word: outcome.entry.word, required: min(settings.copyReps, CopyDrill.maxReps))
                answer = "" // a fresh field for the copies
            }
        }
    }

    /// Enter in the wrong-answer view: counts a copy, or moves on when the drill is off, done or skipped
    /// (Enter on an empty field).
    private func copyOrNext() {
        guard var d = drill, !d.isFinished else { next(); return }
        let result = d.submit(answer)
        drill = d
        if result == .empty { next(); return }
        answer = ""
        if result == .wrong {
            drillMisses += 1
        } else if settings.speakOnAnswer {
            Pronouncer.shared.say(d.word)
        }
        if result == .finished { advance(after: Self.drillDonePause) }
    }

    func next(keepAnswer: Bool = false) {
        if !keepAnswer { answer = "" }
        advanceWork?.cancel()
        drill = nil
        let previous = current
        current = session?.current
        cardSerial += 1
        sessionRemaining = session?.remaining ?? 0
        phase = current == nil ? .done : .asking
        if settings.speakOnShow, let c = current, c != previous { Pronouncer.shared.say(c.word) }
    }

    func skip() {
        session?.skip()
        next()
    }

    /// The pending move to the next card; cancelled when something else (Enter, typing, Skip) moves on first.
    private var advanceWork: DispatchWorkItem?

    private func advance(after pause: Double) {
        let work = DispatchWorkItem { [weak self] in self?.next() }
        advanceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.seconds(pause), execute: work)
    }

    /// Says the current card's word (the speaker button).
    func pronounceCurrent() {
        if let c = current { Pronouncer.shared.say(c.word) }
    }

    /// Cards never answered yet in the decks that are on.
    var unseenCount: Int { cached { entries.filter { state.cards[$0.word] == nil }.count } }

    func practiceCount(_ kind: PracticeKind) -> Int {
        Practice.available(kind, from: entries, states: state.cards, today: today, calendar: calendar)
    }

    /// Adds `Practice.roundSize` new cards to today's schedule (past the daily limit) and starts them.
    func learnMoreNew() {
        state.daily[today.iso, default: DailyStats()].extraNew += Practice.roundSize
        save()
        refreshDue()
        startSession()
    }

    /// Progress is written off the main thread, in order, so an answer never waits for the disk.
    private nonisolated static let saving = DispatchQueue(label: "gloss.state", qos: .userInitiated)

    private func save() {
        guard let store else { return }
        Self.saving.async { [state] in
            do { try store.save(state) } catch { NSLog("Gloss: could not save progress: \(error.localizedDescription)") }
        }
    }

    /// Waits for the last answer to be on disk (before quitting).
    nonisolated static func finishSaving() { saving.sync {} }

    // MARK: Words page

    /// Every word in every deck (on or off), once each, with its meaning and example.
    var allWords: [WordInfo] {
        cached { WordInfo.build(snapshot.entries(for: Set(Deck.allCases)), notes: notes) }
    }

    func loadNotes() {
        notes = noteStore?.load() ?? [:]
    }

    /// Asks Claude for the missing examples (and meanings), 20 words a question, 3 questions at a time.
    func fillMissingExamples() async {
        var waiting = ExampleBatch.batches(allWords)[...]
        guard exampleJob == nil, noteStore != nil, !waiting.isEmpty else { return }
        exampleJob = ExampleJob(total: waiting.count)
        var errors: [Error] = []
        await withTaskGroup(of: Result<[String: WordNote], Error>.self) { group in
            func launch() {
                if let batch = waiting.popFirst() { group.addTask { await Self.examples(for: batch) } }
            }
            for _ in 0..<Self.exampleParallel { launch() }
            for await result in group {
                switch result {
                case .success(let found): keep(found)
                case .failure(let error): errors.append(error)
                }
                exampleJob?.done += 1
                launch()
            }
        }
        exampleJob = nil
        exampleError = errors.last.map { "\(errors.count) group\(errors.count == 1 ? "" : "s") failed: \($0.localizedDescription)" }
    }

    /// One word's example (the Words page's "Get one").
    func fillExample(for info: WordInfo) async {
        guard noteStore != nil else { return }
        switch await Self.examples(for: [info]) {
        case .success(let found):
            keep(found)
            exampleError = found.isEmpty ? "Claude gave no example for “\(info.entry.word)”." : nil
        case .failure(let error):
            exampleError = error.localizedDescription
        }
    }

    private nonisolated static func examples(for words: [WordInfo]) async -> Result<[String: WordNote], Error> {
        do {
            let reply = try await ClaudeRunner.ask(ExampleBatch.prompt(for: words.map { ($0.entry.word, $0.meaning) }))
            return .success(try ExampleBatch.parse(reply, asked: words.map(\.entry.word)))
        } catch {
            return .failure(error)
        }
    }

    private func keep(_ found: [String: WordNote]) {
        if !found.isEmpty, let all = try? noteStore?.merge(found) { notes = all }
    }

    // MARK: New words

    enum AddWordOutcome: Equatable {
        case savedToNotes
        case savedInGloss(note: String?)
        case alreadyInNotes
        case failed(String)
    }

    /// Saves a new word: into the `## 問過的字` table of 單字.md when Gloss may write to the notes
    /// (Settings → Write to my notes), otherwise in Gloss's own list. Either way it joins the New words deck.
    func addWord(_ word: String, meaning: String, example: String) -> AddWordOutcome {
        let new = NewWord(word: Markdown.collapseWhitespace(word), meaning: Markdown.collapseWhitespace(meaning),
                          example: Markdown.collapseWhitespace(example), added: now())
        guard !new.word.isEmpty, !new.meaning.isEmpty else { return .failed("Type the word and its meaning.") }
        var note: String?
        if settings.saveFixMistakes {
            do {
                try VaultWriter.add(new, root: Vault.resolve(settings.vaultPath))
                reloadVault(force: true)
                return .savedToNotes
            } catch AskedTable.Failure.alreadyThere {
                return .alreadyInNotes
            } catch {
                note = "\(error.localizedDescription); kept in Gloss instead."
            }
        }
        guard let wordStore else { return .failed("No place to keep the word.") }
        do {
            try wordStore.add(new)
        } catch {
            return .failed(error.localizedDescription)
        }
        reloadVault(force: true)
        return .savedInGloss(note: note)
    }

    /// The New words cards, newest last.
    var newWords: [VocabEntry] { snapshot.decks[.asked] ?? [] }

    // MARK: Overview and stats

    var weekAnswers: (answered: Int, correct: Int) {
        accuracy(days: 7).reduce((0, 0)) { ($0.0 + $1.answered, $0.1 + $1.correct) }
    }

    var health: EnglishHealth {
        let w = weekAnswers
        return Overview.health(answered: w.answered, correct: w.correct, due: dueCount)
    }

    var streak: (current: Int, best: Int) { cached { Overview.streak(state, today: today, calendar: calendar) } }

    var boxCounts: [Int] { cached { Overview.boxCounts(entries, states: state.cards) } }

    /// Due cards split into never-answered and review cards.
    var dueSplit: (new: Int, review: Int) {
        let new = due.filter { state.cards[$0.word] == nil }.count
        return (new, due.count - new)
    }

    var weekCategories: [CategoryCount] { categoryCounts(days: 7) }

    func recommendation(fixShortcut: String) -> Recommendation {
        Overview.recommend(due: due, week: weekCategories, fixShortcut: fixShortcut, canPractise: !entries.isEmpty)
    }

    func categoryCounts(days: Int) -> [CategoryCount] {
        cached("categories \(days)") {
            GlossStats.categoryCounts(snapshot.mistakes, lastDays: days, today: today, calendar: calendar)
        }
    }

    var topRepeated: [VocabEntry] { cached { GlossStats.topRepeated(snapshot.decks[.spelling] ?? []) } }

    func accuracy(days: Int) -> [DayAccuracy] {
        cached("accuracy \(days)") { GlossStats.accuracy(state, lastDays: days, today: today, calendar: calendar) }
    }
}
