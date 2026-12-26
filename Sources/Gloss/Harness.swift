import AppKit
import QuartzCore
import GlossCore
import SwiftUI

/// The checking modes of the command line. They use the made-up demo deck and keep progress in memory only,
/// so they never touch the vault or state.json. (SelfTest.swift and Recorder.swift hold the other modes.)
@MainActor
enum Harness {
    /// The demo's time, today at 10:00 (outside the default quiet hours) until a check moves it.
    final class Clock {
        var now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    }

    /// Harness windows are drawn far off-screen, so checks never flash a window on the person's screen.
    static let offscreen = NSPoint(x: -30_000, y: -30_000)

    static func demoSettings() -> AppSettings {
        let name = "app.gloss.harness"
        UserDefaults().removePersistentDomain(forName: name)
        let settings = AppSettings(defaults: UserDefaults(suiteName: name)!)
        // A neutral path for pictures and recordings: never show the person's real vault location.
        settings.vaultPath = "/Users/you/Notes/英文"
        return settings
    }

    static func demoModel(_ clock: Clock = Clock()) -> AppModel {
        AppModel(settings: demoSettings(), store: nil, fixedSnapshot: DemoDeck.snapshot, now: { clock.now })
    }

    /// A demo model with a made-up week of practice, so the overview tiles have something to show.
    static func demoModelWithHistory(_ clock: Clock = Clock()) -> AppModel {
        let cal = Calendar.current
        let today = Day(clock.now, calendar: cal)
        var st = GlossState()
        let history: [(Int, Int)] = [(6, 4), (8, 7), (0, 0), (5, 4), (9, 8), (7, 6)]
        for (i, h) in history.enumerated() {
            st.daily[today.adding(days: -(history.count - i), calendar: cal).iso] = DailyStats(answered: h.0, correct: h.1)
        }
        st.cards["quintavel"] = CardState(box: 2, due: clock.now.addingTimeInterval(-3_600))
        st.cards["plexander"] = CardState(box: 1, due: clock.now.addingTimeInterval(-600))
        st.cards["zorbitude"] = CardState(box: 4, due: clock.now.addingTimeInterval(3 * 86_400))
        var snap = DemoDeck.snapshot
        snap.mistakes = MistakeParser.parse(DemoDeck.mistakes, day: today)
            + MistakeParser.parse("- `in monday` → `on Monday` — 星期幾用 on #介系詞\n- `a advice` → `advice` — 不可數 #冠詞", day: today.adding(days: -2, calendar: cal))
        // Examples for some made-up words (the Words page shows both kinds).
        let notes = WordNoteStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("gloss-demo-notes-\(UUID().uuidString).json"))
        try? notes.merge([
            "flumbrance": WordNote(meaning: "容量", example: "We need more flumbrance on the database server before Friday."),
            "quintavel": WordNote(meaning: "閃爍", example: "The status light started to quintavel after the deploy."),
            "zorbitude": WordNote(meaning: "耐心", example: "Debugging a flaky test takes real zorbitude."),
        ])
        return AppModel(settings: demoSettings(), store: nil, fixedSnapshot: snap, initialState: st, noteStore: notes, now: { clock.now })
    }

    static let sampleFix = FixResult(
        fixed: "I want to check the flumbrance of this server.",
        short: "Let me check this server's flumbrance.",
        mistakes: [
            .init(from: "flumberance", to: "flumbrance", why_zh: "中間沒有 e", category: "拼字"),
            .init(from: "want check", to: "want to check", why_zh: "want 後面要接 to + 原形動詞", category: "動詞形式"),
        ])

    // MARK: Windows

    /// Starts a bare app (no menu bar icon, no shortcuts), does the work and quits with its exit code.
    static func run(_ work: @escaping @MainActor () async -> Int32) -> Never {
        Pronouncer.shared.muted = true
        Pronouncer.shared.loadVoicesNow()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = Theme.darkAppearance
        let launched = NSApplication.didFinishLaunchingNotification
        NotificationCenter.default.addObserver(forName: launched, object: nil, queue: .main) { _ in
            Task { exit(await work()) }
        }
        app.run()
        exit(0)
    }

    /// Shows a view in a window far off-screen. Glass is drawn by hand unless `realGlass`.
    static func show<V: View>(_ view: V, size: CGSize? = nil, realGlass: Bool = false) -> NSWindow {
        let host = NSHostingView(rootView: view.environmentObject(Router())
            .environment(\.simulatedGlass, !realGlass).environment(\.colorScheme, .dark))
        host.frame.size = size ?? host.fittingSize
        let window = KeyablePanel(contentRect: NSRect(origin: offscreen, size: host.frame.size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = Theme.darkAppearance
        window.contentView = host
        window.orderFrontRegardless()
        return window
    }

    /// Waits about `count` frames at 60 fps, letting SwiftUI lay out and draw.
    static func frames(_ count: Int) async {
        for _ in 0..<count { await wait(1.0 / 60) }
    }

    static func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// A drawn copy of a view.
    static func picture(of view: NSView) -> NSBitmapImageRep? {
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        if let rep { view.cacheDisplay(in: view.bounds, to: rep) }
        return rep
    }

    /// Writes a file, making its folder when needed.
    @discardableResult
    static func write(_ data: Data?, to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data?.write(to: url)) != nil
    }

    // MARK: Screenshot

    struct Showcase: View {
        let home: AppModel
        let wrong: AppModel
        let windowModel: AppModel
        let nav: Navigator
        private let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        var body: some View {
            HStack(alignment: .top, spacing: 30) {
                VStack(alignment: .leading, spacing: 10) {
                    caption("Menu bar")
                    HStack(spacing: 14) {
                        Spacer()
                        Image(systemName: "wifi")
                        MenuBarLabel(model: home)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .glass(Capsule(), strength: 0.1)
                        Text("10:00")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).frame(width: HomeView.width, height: 28)
                    .glass(Capsule(), strength: 0.02)
                    caption("Click the book icon: quick quiz")
                    QuizView(onBack: {})
                        .environmentObject(wrong)
                        .popoverChrome()
                        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
                }
                VStack(alignment: .leading, spacing: 10) {
                    caption("The Gloss window: today's cards done, extra practice offered")
                    MainWindowView()
                        .environmentObject(windowModel)
                        .environmentObject(nav)
                        .frame(width: 1000, height: 760)
                        .background(Theme.wash)
                        .overlay(alignment: .topLeading) { trafficLights }
                        .clipShape(shape)
                        .overlay(shape.stroke(Color.white.opacity(0.15)))
                        .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                }
            }
            .padding(30)
            .background(AuroraBackdrop())
        }

        private var trafficLights: some View {
            HStack(spacing: 8) {
                Circle().fill(Color(red: 1, green: 0.37, blue: 0.34))
                Circle().fill(Color(red: 1, green: 0.74, blue: 0.18))
                Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25))
            }
            .frame(width: 60, height: 12)
            .padding(.leading, 14).padding(.top, 14)
        }

        private func caption(_ s: String) -> some View {
            Text(s).font(.caption.weight(.bold)).foregroundStyle(.white).shadow(color: .black.opacity(0.25), radius: 2)
        }
    }

    /// `--screenshot <file.png>`: the menu quiz beside the window. `--page <name>` draws only that page of the
    /// window, `--height <points>` makes it taller (to see the bottom of long pages such as Settings).
    static func screenshot(to path: String, page: Page?, height: Double) async -> Int32 {
        let nav = Navigator()
        nav.page = page ?? .quiz
        let window: NSWindow
        if page == nil {
            let wrong = demoModel()
            wrong.answer = "flumberance"
            wrong.submit()
            // A model whose due cards are all answered, for the "keep practising" screen.
            let done = demoModelWithHistory()
            answerAll(done)
            window = show(Showcase(home: demoModelWithHistory(), wrong: wrong, windowModel: done, nav: nav))
        } else {
            window = show(MainWindowView().environmentObject(demoModelWithHistory()).environmentObject(nav)
                .frame(width: 1000, height: height).background(Theme.wash).background(Theme.navy))
        }
        let host = window.contentView!
        await frames(110)
        // Fit again: the views fill in their data after the first layout.
        window.setContentSize(host.fittingSize)
        await frames(10)
        host.layoutSubtreeIfNeeded()
        let ok = write(picture(of: host)?.representation(using: .png, properties: [:]), to: path)
        print(ok ? "Saved screenshot to \(path)" : "Could not save screenshot")
        return ok ? 0 : 1
    }

    /// Answers every card of the round, all of them right.
    static func answerAll(_ model: AppModel) {
        model.openQuiz()
        while let card = model.current {
            model.answer = card.word
            model.submit()
            model.next()
        }
    }

    // MARK: Claude

    /// `--claude-check [model]`: the real Claude, warmed first; times a word look-up, a fix and examples.
    static func claudeCheck(model: String) async -> Int32 {
        ClaudeRunner.model = model
        ClaudeRunner.keepWarm = true
        let start = Date()
        ClaudeRunner.prewarm()
        while !ClaudeRunner.isReady, Date().timeIntervalSince(start) < 30 { await wait(0.1) }
        print(String(format: "Claude ready after %.1f s (model %@)", Date().timeIntervalSince(start), model))

        func time(_ name: String, _ question: () async throws -> String) async {
            while !ClaudeRunner.isReady { await wait(0.1) }
            await wait(5)
            let start = Date()
            do {
                let answer = try await question()
                print(String(format: "%@: %.1f s → %@", name, Date().timeIntervalSince(start), answer))
            } catch {
                print("\(name) failed: \(error.localizedDescription)")
            }
        }
        await time("look-up") {
            let found = try await ClaudeRunner.lookUp("serendipitous")
            return "\(found.word) | \(found.meaning_zh) | \(found.example)"
        }
        await time("fix") {
            let fix = try await ClaudeRunner.fix("I want check the logs of this server yesterday, it have many error.")
            let mistakes = fix.mistakes.map { "\($0.from)→\($0.to) #\($0.category) \($0.why_zh)" }.joined(separator: "; ")
            return "\(fix.fixed) | \(fix.short) | \(fix.mistakes.count) mistakes: \(mistakes)"
        }
        await time("examples") {
            let words = [("deprecate", "棄用"), ("throttle", "節流"), ("idempotent", ""), ("rollback", "回滾")]
            let notes = try ExampleBatch.parse(await ClaudeRunner.ask(ExampleBatch.prompt(for: words)), asked: words.map(\.0))
            let lines = notes.sorted { $0.key < $1.key }.map { "\n  \($0.key): \($0.value.meaning) | \($0.value.example)" }
            return "\(notes.count) notes for \(words.count) words" + lines.joined()
        }
        ClaudeRunner.stopSpare()
        return 0
    }

    /// `--fill-examples`: fills the missing examples for the person's real words (Gloss's word-notes.json,
    /// never the vault), as the Words page button does.
    static func fillExamples() async -> Int32 {
        let settings = AppSettings()
        ClaudeRunner.model = settings.claudeModel
        ClaudeRunner.keepWarm = false
        let model = AppModel(settings: settings, store: .standard, wordStore: .standard, noteStore: .standard)
        func filled() -> Int { model.allWords.filter { !$0.example.isEmpty }.count }
        let before = filled(), start = Date()
        await model.fillMissingExamples()
        print(String(format: "examples: %d → %d of %d words in %.0f s%@", before, filled(), model.allWords.count,
                     Date().timeIntervalSince(start), model.exampleError.map { " — \($0)" } ?? ""))
        return 0
    }
}
