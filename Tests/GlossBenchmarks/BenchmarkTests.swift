import AppKit
import GlossCore
import SwiftUI
import XCTest
@testable import Gloss

/// Times the paths a person waits for. Skipped unless GLOSS_BENCH=1:
///
///     GLOSS_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter GlossBenchmarks
///
/// It builds a made-up vault (about 330 words and 66 days of mistakes) in a temporary folder.
/// GLOSS_BENCH_VAULT=<folder> uses a *copy* of that vault instead; the original is only read.
/// Each line prints the median of the runs in milliseconds.
@MainActor
final class BenchmarkTests: XCTestCase {
    private static var folder: URL!
    private static let day = Date()

    override class func setUp() {
        super.setUp()
        guard ProcessInfo.processInfo.environment["GLOSS_BENCH"] != nil else { return }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("gloss-bench-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let vault = folder.appendingPathComponent("vault")
        if let real = ProcessInfo.processInfo.environment["GLOSS_BENCH_VAULT"] {
            let from = Vault.resolve(real)
            try! FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
            for name in [Vault.vocabFile, Vault.mistakesFolder] {
                try! FileManager.default.copyItem(at: from.appendingPathComponent(name).resolvingSymlinksInPath(),
                                                  to: vault.appendingPathComponent(name))
            }
        } else {
            try! writeVault(to: vault)
        }
    }

    override class func tearDown() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    override func setUpWithError() throws {
        try XCTSkipIf(Self.folder == nil, "set GLOSS_BENCH=1 to run the benchmarks")
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.appearance = Theme.darkAppearance
        Pronouncer.shared.muted = true
    }

    // MARK: Made-up data

    private static func word(_ i: Int) -> String {
        let a = ["flum", "quint", "zorb", "plex", "snarv", "glint", "brask", "trem", "voll", "krand"]
        let b = ["bran", "av", "it", "and", "el", "wis", "or", "ul", "em", "ost"]
        let c = ["ce", "el", "ude", "er", "ous", "le", "ity", "ment"]
        return a[i % 10] + b[i / 10 % 10] + c[i / 100 % 8]
    }

    private static func writeVault(to vault: URL) throws {
        var text = "# Demo\n"
        for (heading, columns, range) in [("## 拼字", "| 正確拼法 | 你打的 | 中文 | 記法 | 次數 |", 0..<200),
                                          ("## 用字", "| 該用 | 你用的 | 中文 | 差別 | 次數 |", 200..<270),
                                          ("## 問過的字", "| 字 | 中文 | 例句 |", 270..<328)] {
            let asked = heading == "## 問過的字"
            text += "\n\(heading)（demo）\n\n\(columns)\n|\(String(repeating: "---|", count: asked ? 3 : 5))\n"
            for i in range {
                let w = word(i)
                text += asked ? "| \(w) | 意思\(i)、另一個 | Please *check* the \(w) before the next release. |\n"
                    : "| \(w) | \(w.dropLast()), \(w)x | 意思\(i) | \(w.prefix(3)) + **\(w.dropFirst(3))**，結尾是 `-\(w.suffix(2))` | \(i % 7 + 1) |\n"
            }
        }
        let log = vault.appendingPathComponent(Vault.mistakesFolder)
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
        try text.write(to: vault.appendingPathComponent(Vault.vocabFile), atomically: true, encoding: .utf8)
        let today = Day(day, calendar: .current)
        for back in 0..<66 {
            let lines = (0..<45).map { i in
                "- `a \(word(i + back)) have` → `the \(word(i + back)) has` — 第三人稱單數，特定的那個 #\(MistakeCategory.known[(i + back) % 7])"
            }
            try (lines.joined(separator: "\n") + "\n").write(
                to: log.appendingPathComponent("\(today.adding(days: -back, calendar: .current).iso).md"), atomically: true, encoding: .utf8)
        }
    }

    /// A state file with progress on two thirds of the words and 120 days of answers.
    private func writeState() throws -> StateStore {
        let store = StateStore(url: Self.folder.appendingPathComponent("state.json"))
        var state = GlossState()
        let today = Day(Self.day, calendar: .current)
        let words = Vault.load(path: Self.folder.appendingPathComponent("vault").path).entries(for: Set(Deck.allCases))
        for (i, e) in words.enumerated() where i % 3 != 0 {
            state.cards[e.word] = CardState(box: i % 5 + 1, due: Self.day.addingTimeInterval(Double(i % 9 - 4) * 86_400),
                                            reviews: 4, correct: 3, lastReviewed: Self.day.addingTimeInterval(-90_000))
        }
        for back in 1...120 {
            state.daily[today.adding(days: -back, calendar: .current).iso] = DailyStats(answered: 12, correct: 10)
        }
        try store.save(state)
        return store
    }

    private func settings() -> AppSettings {
        let name = "app.gloss.benchmark"
        UserDefaults().removePersistentDomain(forName: name)
        let s = AppSettings(defaults: UserDefaults(suiteName: name)!)
        s.vaultPath = Self.folder.appendingPathComponent("vault").path
        s.usageDeck = true
        s.newPerDay = 50
        s.copyReps = 0
        s.welcomeDone = true
        return s
    }

    private func model() throws -> AppModel { AppModel(settings: settings(), store: try writeState()) }

    // MARK: Timing

    /// Runs `body` `runs` times after a warm-up and prints the median. `prepare` is not timed.
    private func bench(_ name: String, runs: Int = 30, prepare: () throws -> Void = {}, _ body: () throws -> Void) throws {
        var ms: [Double] = []
        for i in 0..<(runs + 3) {
            try prepare()
            let start = DispatchTime.now().uptimeNanoseconds
            try autoreleasepool { try body() }
            if i >= 3 { ms.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) }
        }
        ms.sort()
        print("BENCH", name.padding(toLength: 34, withPad: " ", startingAt: 0),
              String(format: "median %9.3f ms   min %9.3f   max %9.3f", ms[ms.count / 2], ms[0], ms[ms.count - 1]))
    }

    /// Lets SwiftUI take in the last change, then lays out and draws the window.
    private func draw(_ window: NSWindow) {
        RunLoop.main.run(mode: .default, before: Date())
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    private func window<V: View>(_ view: V, _ m: AppModel, page: Page = .overview) -> NSWindow {
        let nav = Navigator()
        nav.page = page
        let host = NSHostingView(rootView: view.environmentObject(m).environmentObject(Router()).environmentObject(nav)
            .environment(\.colorScheme, .dark))
        host.frame.size = CGSize(width: 1000, height: 760)
        let w = KeyablePanel(contentRect: NSRect(x: -30_000, y: -30_000, width: 1000, height: 760),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.orderFrontRegardless()
        return w
    }

    private func close(_ w: NSWindow) { w.contentView = nil; w.orderOut(nil) }

    // MARK: Data paths

    func testVault() throws {
        let path = Self.folder.appendingPathComponent("vault").path
        try bench("vault: read and parse all") { _ = Vault.load(path: path) }
        let m = try model()
        try bench("vault: check, nothing changed") { m.reloadVault() }
        let today = Self.folder.appendingPathComponent("vault/\(Vault.mistakesFolder)/\(Day(Self.day, calendar: .current).iso).md")
        if !FileManager.default.fileExists(atPath: today.path) { try "".write(to: today, atomically: true, encoding: .utf8) }
        try bench("vault: one note changed", prepare: {
            let log = try FileHandle(forWritingTo: today)
            try log.seekToEnd()
            try log.write(contentsOf: Data("- `he go` → `he goes` — 第三人稱 #動詞形式\n".utf8))
            try log.close()
        }) { m.reloadVault() }
    }

    func testLaunch() throws {
        let store = try writeState(), s = settings()
        try bench("launch: load notes and progress") { _ = AppModel(settings: s, store: store) }
    }

    func testOverviewData() throws {
        let m = try model()
        // What HomeView reads for one drawing, right after the data changed.
        try bench("overview: numbers for one drawing", prepare: { m.reloadVault(force: true) }) {
            for _ in 0..<3 { _ = m.health }
            _ = (m.entries.count, m.dueSplit, m.weekAnswers, m.accuracy(days: 7), m.streak, m.boxCounts)
            for _ in 0..<2 { _ = m.weekCategories }
            _ = m.recommendation(fixShortcut: "⌃⌥E")
        }
    }

    func testAnswer() throws {
        let m = try model()
        m.startSession()
        try bench("quiz: check one answer and save") {
            m.answer = m.current!.word
            m.submit()
            m.next()
        }
    }

    // MARK: Screens

    func testOpenScreens() throws {
        let m = try model()
        for page in [Page.overview, .quiz, .words, .stats] {
            var w: NSWindow!
            try bench("open page: \(page.rawValue)", runs: 15, prepare: { if let w { close(w) } }) {
                w = window(MainWindowView(), m, page: page)
                draw(w)
            }
            close(w)
        }
    }

    func testTypeInQuiz() throws {
        let m = try model()
        m.startSession()
        let w = window(QuizView(width: 600, showsFooter: false), m)
        draw(w)
        var n = 0
        try bench("quiz: type one letter", runs: 60, prepare: { n += 1 }) {
            m.answer = String(repeating: "a", count: n % 6 + 1)
            draw(w)
        }
        close(w)
    }

    func testSearchWords() throws {
        let m = try model()
        let w = window(WordsView(), m)
        for _ in 0..<5 { draw(w) }
        func field(_ v: NSView) -> NSTextField? {
            if let f = v as? NSTextField, f.isEditable { return f }
            return v.subviews.lazy.compactMap(field).first
        }
        let search = try XCTUnwrap(field(w.contentView!))
        w.makeKey()
        w.makeFirstResponder(search)
        let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
        var n = 0
        try bench("words: type one letter in search", runs: 40, prepare: { n += 1 }) {
            if n % 5 == 0 { editor.selectAll(nil); editor.insertText("", replacementRange: editor.selectedRange()) }
            else { editor.insertText("e", replacementRange: editor.selectedRange()) }
            draw(w)
        }
        close(w)
    }

    func testVoices() throws {
        try bench("voices: refresh on activation", runs: 10) { Pronouncer.shared.reloadVoices() }
    }
}
