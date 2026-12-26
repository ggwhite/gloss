import AppKit
import GlossCore
import SwiftUI

/// `--self-test <file.json>`: works Gloss as a person does, off-screen and with the demo deck, and reports each step.
@MainActor
enum SelfTest {
    struct Step: Codable {
        var step: String
        var passed: Bool
        var detail: String
    }
    private struct Report: Codable {
        var version = 1
        var steps: [Step]
    }
    private static var steps: [Step] = []

    private static func check(_ step: String, _ passed: Bool, _ detail: String) {
        steps.append(Step(step: step, passed: passed, detail: detail))
        print("\(passed ? "PASS" : "FAIL") \(step): \(detail)")
    }

    private static var exitCode: Int32 { steps.allSatisfy(\.passed) ? 0 : 1 }

    static func run(to path: String) async -> Int32 {
        await quizAndPages()
        checkFixReply()
        checkNudges()
        await checkFocus()
        await checkTyping()
        await checkCopyDrill()
        checkAddWord()
        await checkWaitingClaude()
        await checkIdleCPU()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        Harness.write(try? encoder.encode(Report(steps: steps)), to: path)
        return exitCode
    }

    /// `--cpu-check`: only the idle-CPU measurement (GLOSS_HOLD=1 waits 20 s after hiding, for sampling).
    static func runCPUCheck() async -> Int32 {
        await checkIdleCPU()
        if ProcessInfo.processInfo.environment["GLOSS_HOLD"] != nil { await Harness.wait(20) }
        return exitCode
    }

    // MARK: Quiz, pages and overview

    private static func quizAndPages() async {
        let clock = Harness.Clock()
        let model = Harness.demoModel(clock)
        model.openQuiz()
        let quiz = Harness.show(QuizView().environmentObject(model).background(Theme.navy))
        let pages = Page.allCases.map { page in
            let nav = Navigator()
            nav.page = page
            return Harness.show(MainWindowView().environmentObject(Harness.demoModelWithHistory()).environmentObject(nav)
                .frame(width: 1000, height: 760).background(Theme.navy))
        }
        let home = Harness.demoModelWithHistory()
        let homeWindow = Harness.show(PopoverRoot().environmentObject(home).background(Theme.navy))

        checkLoading(model)
        let prompt = model.current.map(CardPrompt.text(for:)) ?? "none"
        await Harness.frames(90) // the fade-in animations
        let ink = ink(in: quiz)
        check("hud", model.dueCount == 5 && prompt == "容量 → f_________ (10)" && ink > 0.01,
              "badge shows \(model.dueCount) due; prompt “\(prompt)”; quiz view drawn (\(String(format: "%.1f", ink * 100))% ink)")
        checkRound(model, clock)
        checkPronunciation(model)

        let pageInk = zip(Page.allCases, pages.map(ink(in:)))
        check("window", pageInk.allSatisfy { $0.1 > 0.05 },
              "one main window with \(Page.allCases.count) pages: "
                + pageInk.map { "\($0.0.title) \(String(format: "%.0f", $0.1 * 100))%" }.joined(separator: ", ") + " ink")
        checkHome(home, ink: Self.ink(in: homeWindow))
    }

    /// The demo deck parses; the real vault is only read (if it exists).
    private static func checkLoading(_ model: AppModel) {
        let real = Vault.load(path: Vault.defaultPath)
        let info = real.problems.isEmpty
            ? "real vault read-only: \(real.decks[.spelling]?.count ?? 0) spelling, \(real.decks[.usage]?.count ?? 0) word-choice cards, \(real.mistakes.count) mistake lines"
            : "real vault not checked (\(real.problems.joined(separator: "; ")))"
        check("load", model.entries.count == 5, "demo deck: \(model.entries.count) cards; \(info)")
    }

    /// Answers the current card and goes to the next one.
    private static func answer(_ text: String, _ model: AppModel) {
        model.answer = text
        model.submit()
        model.next()
    }

    private static func checkRound(_ model: AppModel, _ clock: Harness.Clock) {
        // A wrong answer shows the right spelling, marks the wrong letter and requeues the card.
        model.answer = "flumberance"
        model.submit()
        if case .wrong(let o) = model.phase {
            let marked = zip(o.entry.word, o.wrongMask).filter(\.1).map { String($0.0) }.joined()
            let card = model.state.cards[o.entry.word]
            let minutes = card.map { Int($0.due.timeIntervalSince(clock.now) / 60) } ?? -1
            check("act", !o.correct && marked == "r" && card?.box == 1 && minutes == 10 && !o.entry.hint.isEmpty,
                  "typed “flumberance”: shown “\(o.entry.word)”, wrong letter “\(marked)”, hint “\(o.entry.hint)”, box \(card?.box ?? 0), back in \(minutes) min")
        } else {
            check("act", false, "no wrong-answer view")
        }
        model.next()

        // A right answer gives the green check and moves to the next card.
        let first = model.current?.word ?? "", left = model.sessionRemaining
        model.answer = "  \(first.uppercased()) "
        model.submit()
        let gotCheck = if case .correct = model.phase { true } else { false }
        model.next()
        let second = model.current?.word
        check("move", gotCheck && second != nil && second != first && model.sessionRemaining == left - 1,
              "answered “\(first)” (case and spaces ignored) → green check → next card “\(second ?? "none")”, \(model.sessionRemaining) left")

        // The wrong card comes back later in the same round.
        var seen: [String] = []
        while let card = model.current, seen.count < 5 {
            seen.append(card.word)
            answer(card.word, model)
        }
        check("requeue", seen.contains("flumbrance") && model.phase == .done, "rest of the round: \(seen.joined(separator: ", "))")

        // After the day's cards are done, extra rounds still work and leave the schedule alone.
        func today() -> DailyStats { model.state.stats(for: model.today) }
        let schedule = model.state.cards
        model.startPractice(.hardest)
        let hardest = model.current?.word
        answer(hardest ?? "", model)
        let practised = model.isPracticing && hardest != nil && model.state.cards == schedule
            && today().practiced == 1 && model.practiceCount(.today) == 5
        let extra = today().extraNew
        model.learnMoreNew()
        check("practice", practised && today().extraNew == extra + Practice.roundSize && !model.isPracticing,
              "after all cards were done: practice round “hardest” starts with “\(hardest ?? "none")”; answering it left every box and due time unchanged; \(today().practiced) practice answer counted; “Today's words” offers \(model.practiceCount(.today)); “Learn more” raised today's new-card limit by \(Practice.roundSize)")

        // Answered correctly today → not due again today; due again tomorrow.
        func isDue() -> Bool { model.dueCards().contains { $0.word == first } }
        clock.now += 3_600
        let dueLater = isDue()
        clock.now = Calendar.current.date(byAdding: .day, value: 1, to: clock.now)!
        check("schedule", !dueLater && isDue(),
              "“\(first)” due 1 h later: \(dueLater); due tomorrow: \(isDue()) (box 1 → 10 min, 1 day after a correct answer)")
    }

    /// The speaker button and the spoken answer (muted here; what would be said is recorded).
    private static func checkPronunciation(_ model: AppModel) {
        let speaker = Pronouncer.shared
        model.startSession()
        let count = speaker.spokenCount, word = model.current?.word
        model.pronounceCurrent()
        let buttonSaid = speaker.lastSpoken
        model.answer = "zzz"
        model.submit()
        check("pronounce", word != nil && buttonSaid == word && speaker.lastSpoken == word
                && speaker.spokenCount == count + 2 && speaker.voices.allSatisfy { !$0.isRobotic },
              "speaker button says “\(buttonSaid ?? "nothing")”; after an answer it says “\(speaker.lastSpoken ?? "nothing")” (voice \(speaker.current?.title ?? "en-US fallback"), best of \(speaker.voices.count) English voices (robotic engines left out), \(Pronouncer.rateFactor)× speed)")
    }

    private static func checkHome(_ home: AppModel, ink: Double) {
        let advice = home.recommendation(fixShortcut: "⌃⌥E"), week = home.weekAnswers
        home.showingQuiz = true
        check("home", home.health != .gettingStarted && home.streak.current == 3 && advice.action == .quiz
                && home.boxCounts.reduce(0, +) == 5 && ink > 0.05 && home.showingQuiz,
              "English Health: \(home.health.rawValue) (\(week.correct)/\(week.answered) in 7 days); streak \(home.streak.current); boxes \(home.boxCounts); recommendation “\(advice.title)”; Start Quiz opens the quiz; overview drawn (\(String(format: "%.0f", ink * 100))% ink)")
    }

    /// Share of pixels that differ clearly from the plain background: a blank picture gives about 0.
    private static func ink(in window: NSWindow) -> Double {
        guard let picture = Harness.picture(of: window.contentView!) else { return 0 }
        let paper = NSColor(Theme.navy).usingColorSpace(.deviceRGB)!
        var ink = 0, total = 0
        for y in stride(from: 0, to: picture.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: picture.pixelsWide, by: 2) {
                total += 1
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let difference = abs(color.redComponent - paper.redComponent) + abs(color.greenComponent - paper.greenComponent)
                    + abs(color.blueComponent - paper.blueComponent)
                if difference > 0.25 { ink += 1 }
            }
        }
        return total == 0 ? 0 : Double(ink) / Double(total)
    }

    // MARK: Parts that run without other apps

    private static func checkFixReply() {
        let fix = try? FixPrompt.parse("```json\n{\"fixed\":\"He goes.\",\"short\":\"He goes.\",\"mistakes\":[]}\n```")
        check("fix_json", fix?.fixed == "He goes.", "claude reply parsed: \(fix?.fixed ?? "failed")")
    }

    private static func checkNudges() {
        func nudges(at hour: Int) -> Bool {
            NudgePolicy.shouldNudge(now: Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date())!,
                                    lastNudge: nil, intervalMinutes: 60, dueCount: 3, quiet: .default, calendar: .current)
        }
        check("nudge", nudges(at: 10) && !nudges(at: 23),
              "10:00 → nudge \(nudges(at: 10)); 23:00 (quiet hours) → nudge \(nudges(at: 23))")
    }

    // MARK: Typing in the quiz

    /// The quiz in a real (off-screen) window with the keyboard cursor.
    private static func openQuiz(_ model: AppModel) async -> NSWindow {
        let window = Harness.show(QuizView(width: 480, showsFooter: false).environmentObject(model),
                                  size: CGSize(width: 480, height: 640), realGlass: true)
        window.makeKey()
        await Harness.frames(30)
        return window
    }

    private static func field(in window: NSWindow) -> NSTextView? {
        (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil }
    }

    /// Types through the text field, as the keyboard does, and presses Enter. False without a cursor in the field.
    @discardableResult
    private static func type(_ text: String, in window: NSWindow) -> Bool {
        guard let field = field(in: window) else { return false }
        field.insertText(text, replacementRange: field.selectedRange())
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        return true
    }

    /// Where the cursor is after each card: the next one can be typed without clicking.
    private static func checkFocus() async {
        let model = Harness.demoModel()
        let window = await openQuiz(model)
        let atStart = field(in: window) != nil
        let first = model.current
        model.answer = first?.word ?? ""
        model.submit() // right answer → green check, then the next card by itself
        await Harness.frames(Int(AppModel.correctPause * 60) + 30)
        let second = model.current
        let afterCorrect = field(in: window) != nil
        model.answer = "zzz"
        model.submit() // wrong answer
        model.submit() // Enter again → next card
        await Harness.frames(30)
        let afterWrong = field(in: window) != nil
        let third = model.current
        model.answer = third?.word ?? ""
        model.submit() // right; now type during the green-check pause
        model.answer = "q"
        let typedThrough = model.phase == .asking && model.answer == "q" && model.current != third
        await Harness.frames(30)
        check("focus", atStart && afterCorrect && afterWrong && typedThrough && second != first,
              "cursor in the answer field: at start \(atStart), after a right answer \(afterCorrect), after a wrong answer + Enter \(afterWrong); typing during the green check went to the next card keeping “q”: \(typedThrough)")
    }

    /// Every right answer typed through the field moves on to the next card by itself.
    private static func checkTyping() async {
        let model = Harness.demoModel()
        let window = await openQuiz(model)
        var log: [String] = []
        var ok = true
        while ok, log.count < 5, let card = model.current {
            ok = type(card.word, in: window)
            await Harness.frames(Int(AppModel.correctPause * 60) + 24)
            ok = ok && model.current != card && (model.phase == .asking || model.phase == .done)
            log.append("\(card.word) → \(ok ? model.current?.word ?? "done" : "STUCK (\(model.phase))")")
        }
        check("auto-next", ok && log.count == 5,
              "typed and pressed Enter for \(log.count) right answers: " + log.joined(separator: ", "))
    }

    /// Wrong answer, then the copy drill: a bad copy does not count, three right copies finish it, and the
    /// next card comes by itself.
    private static func checkCopyDrill() async {
        let model = Harness.demoModel()
        model.settings.copyReps = 3
        let window = await openQuiz(model)
        guard let card = model.current else { return check("copy-drill", false, "no card") }
        type("x" + card.word, in: window)
        let started = model.drill?.required == 3 && model.answer.isEmpty
        var log = ["wrong answer → drill of \(model.drill?.required ?? 0), field cleared \(model.answer.isEmpty)"]
        await Harness.frames(12)
        type(String(card.word.dropLast()), in: window)
        let missed = model.drill?.done == 0 && model.drillMisses == 1
        log.append("bad copy → \(model.drill?.done ?? -1) counted, \(model.drillMisses) miss")
        await Harness.frames(12)
        let typed = (0..<3).allSatisfy { _ in type(card.word, in: window) }
        let finished = model.drill?.isFinished == true
        log.append("3 right copies → finished \(finished)")
        await Harness.frames(Int(AppModel.drillDonePause * 60) + 24)
        let moved = model.current != card && model.phase == .asking && model.drill == nil
        log.append("then the next card by itself: \(moved ? model.current?.word ?? "-" : "no")")
        check("copy-drill", started && missed && typed && finished && moved, "“\(card.word)”: " + log.joined(separator: "; "))
    }

    // MARK: Adding words

    /// Adding new words: into a temporary vault's ## 問過的字 table when writing to notes is on, else into
    /// Gloss's own list; duplicates are refused; the words join the deck and can be practised at once.
    private static func checkAddWord() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gloss-addword-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent(Vault.vocabFile)
        Harness.write(Data((DemoDeck.markdown + "\n\n## 問過的字\n\n| 字 | 中文 | 例句 |\n|---|---|---|\n| quorble | 抱怨 | Don't quorble. |\n").utf8), to: note.path)
        let settings = Harness.demoSettings()
        settings.vaultPath = folder.path
        settings.saveFixMistakes = true
        let store = NewWordStore(url: folder.appendingPathComponent("words.json"))
        let model = AppModel(settings: settings, store: nil, wordStore: store, now: { Harness.Clock().now })

        let first = model.addWord("zelquin", meaning: "微調", example: "Please zelquin the config.")
        let inFile = (try? String(contentsOf: note, encoding: .utf8))?.contains("| zelquin | 微調 | Please zelquin the config. |") ?? false
        let again = model.addWord("Zelquin", meaning: "x", example: "")
        settings.saveFixMistakes = false
        let second = model.addWord("plimbo", meaning: "小狗", example: "")
        let kept = store.load().map(\.word), deck = model.newWords.map(\.word)
        model.practise(model.newWords)
        let practising = model.isPracticing && model.current.map { deck.contains($0.word) } == true
        check("add-word", first == .savedToNotes && inFile && again == .alreadyInNotes && second == .savedInGloss(note: nil)
                && kept == ["plimbo"] && Set(deck) == ["quorble", "zelquin", "plimbo"] && practising,
              "to notes: \(first == .savedToNotes ? "saved" : "\(first)"), row in 單字.md \(inFile); again: \(again == .alreadyInNotes ? "refused as a duplicate" : "\(again)"); notes off: \(second == .savedInGloss(note: nil) ? "kept in Gloss" : "\(second)") \(kept); New words deck: \(deck); practise now: \(practising)")
    }

    // MARK: The waiting Claude

    /// A stand-in `claude` script (1 s to start, then answers at once): it is started ahead, answers a look-up
    /// and a fix quickly, and the next one is started after each answer.
    private static func checkWaitingClaude() async {
        let files = FileManager.default
        let script = files.temporaryDirectory.appendingPathComponent("gloss-fake-claude-\(UUID().uuidString).py")
        let source = """
        #!/usr/bin/env python3
        import sys, json, time
        time.sleep(1.0)
        print(json.dumps({"type": "system", "subtype": "init"}), flush=True)
        for line in sys.stdin:
            try:
                text = json.loads(line)["message"]["content"]
            except Exception:
                continue
            if "For each English word below" in text:
                words = [l[2:].split(" (")[0].strip() for l in text.splitlines() if l.startswith("- ")]
                res = json.dumps({"items": [{"word": w, "meaning_zh": "意思", "example": "A sentence with " + w + "."} for w in words]})
            elif "met an English word" in text:
                res = json.dumps({"word": "zelquin", "meaning_zh": "微調", "example": "Please zelquin it."})
            else:
                res = json.dumps({"fixed": "He goes home.", "short": "He goes.", "mistakes": []})
            print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": res}), flush=True)
        """
        Harness.write(Data(source.utf8), to: script.path)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        ClaudeRunner.stopSpare()
        ClaudeRunner.override = (script.path, ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
        ClaudeRunner.keepWarm = true
        ClaudeRunner.prewarm()

        var log: [String] = []
        var ok = true
        func note(_ good: Bool, _ text: String) {
            ok = ok && good
            log.append(text)
        }
        await Harness.wait(2)
        note(ClaudeRunner.isReady, "ready ahead: \(ClaudeRunner.isReady)")
        var start = Date()
        let word = try? await ClaudeRunner.lookUp("zelqin")
        var seconds = Date().timeIntervalSince(start)
        note(word?.word == "zelquin" && seconds < 0.8,
             word.map { String(format: "look-up “zelqin” → “%@” %@ in %.2f s", $0.word, $0.meaning_zh, seconds) } ?? "look-up failed")
        await Harness.wait(2)
        note(ClaudeRunner.isReady, "next one ready: \(ClaudeRunner.isReady)")
        start = Date()
        let fix = try? await ClaudeRunner.fix("He go home.")
        seconds = Date().timeIntervalSince(start)
        note(fix?.fixed == "He goes home." && seconds < 0.8,
             fix.map { String(format: "fix → “%@” in %.2f s", $0.fixed, seconds) } ?? "fix failed")

        // The waiting one ends by itself: another must start.
        await Harness.wait(1.5)
        if let pid = ClaudeRunner.sparePID {
            kill(pid, SIGTERM)
            await Harness.wait(4.5)
            let replaced = ClaudeRunner.sparePID.map { $0 != pid } ?? false
            note(replaced, "ended on purpose → a new one \(replaced ? "started" : "did NOT start")")
        } else {
            note(false, "no waiting Claude to end")
        }

        // Words page: fill the missing examples for the demo deck through the same stand-in.
        let notes = WordNoteStore(url: files.temporaryDirectory.appendingPathComponent("gloss-notes-\(UUID().uuidString).json"))
        let model = AppModel(settings: Harness.demoSettings(), store: nil, fixedSnapshot: DemoDeck.snapshot, noteStore: notes)
        func filled() -> Int { model.allWords.filter { !$0.example.isEmpty }.count }
        let before = filled(), total = model.allWords.count
        await model.fillMissingExamples()
        note(filled() == total && model.allWords.allSatisfy { !$0.meaning.isEmpty } && model.exampleJob == nil,
             "examples \(before)/\(total) → \(filled())/\(total)")
        try? files.removeItem(at: notes.url)

        // Never start the real Claude from a test: keep no waiting one after the stand-in is gone.
        ClaudeRunner.keepWarm = false
        await Harness.wait(0.5) // let started spares settle, then stop them
        ClaudeRunner.stopSpare()
        ClaudeRunner.override = nil
        try? files.removeItem(at: script)
        check("claude-warm", ok, log.joined(separator: "; "))
    }

    // MARK: Idle CPU

    /// The main window with its drifting wash and floating logo: shown (nearly invisible, never clickable),
    /// then hidden as when it is closed. Measures CPU in both states; hidden must be close to zero.
    private static func checkIdleCPU() async {
        // Tear down the earlier steps' test windows first, so only this window is measured.
        for old in NSApp.windows {
            old.contentView = nil
            old.orderOut(nil)
        }
        let model = Harness.demoModelWithHistory()
        model.settings.welcomeDone = true
        let window = Harness.show(MainWindowView().environmentObject(model).environmentObject(Navigator())
            .background(AnimatedWash()).trackWindowVisibility(), size: CGSize(width: 900, height: 640), realGlass: true)
        window.alphaValue = 0.01 // on screen so it counts as visible, but not noticeable
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSScreen.main?.visibleFrame.origin ?? .zero)
        window.makeKey() // in front and key, as when the person is using it (1% opaque, no clicks or keys)
        await Harness.wait(1.5)
        let inUse = window.isKeyWindow && window.occlusionState.contains(.visible)
        let shown = await cpuPercent(over: 4)
        window.orderOut(nil) // what closing the window does
        await Harness.wait(1.5)
        let hidden = await cpuPercent(over: 6)
        check("idle-cpu", hidden < 1.5,
              String(format: "main window in use (key: %@): %.1f%% CPU; after it is closed: %.1f%% CPU (must be under 1.5%%)",
                     inUse ? "yes" : "no", shown, hidden))
    }

    private static func cpuPercent(over seconds: Double) async -> Double {
        let start = Date(), before = clock()
        await Harness.wait(seconds)
        return Double(clock() - before) / Double(CLOCKS_PER_SEC) / Date().timeIntervalSince(start) * 100
    }
}
