import Foundation
import GlossCore
import os

/// Runs Claude Code for Fix My English and for looking up new words.
///
/// Starting `claude` costs about 5 s before the model even sees the question (measured: 5.3 s for "ok"),
/// so one is started ahead of time and waits (`WarmClaude`): asking it takes about 2 s. Each question
/// gets a fresh process (no history carries over); the next one is started in the background.
/// It runs without the person's hooks, MCP servers or tools (`--setting-sources project`,
/// `--strict-mcp-config`, `--tools ""`), so a fix never sets off their own automations.
enum ClaudeRunner {
    enum Failure: Error, LocalizedError {
        case notFound
        case timedOut
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notFound:
                return "The `claude` command was not found. Install Claude Code (https://claude.com/claude-code), then check that `command -v claude` works in Terminal."
            case .timedOut:
                return "Claude did not answer within \(Int(FixPrompt.timeout)) seconds. Try again, or try a shorter selection."
            case .failed(let why):
                return "Claude could not answer.\n\(why.prefix(600))"
            }
        }
    }

    /// Model for Fix My English and word look-ups (Settings). "haiku" is fastest.
    nonisolated(unsafe) static var model = "haiku"
    /// Keep one Claude started and waiting (Settings).
    nonisolated(unsafe) static var keepWarm = true
    /// A spare older than this is replaced (seconds). See MECHANICS.md.
    static let spareMaxAge: TimeInterval = 60 * 60

    /// For the self-test: a stand-in `claude` (path and PATH) instead of the real one.
    nonisolated(unsafe) static var override: (path: String, pathEnv: String)?

    private struct Shared {
        /// Where `claude` is, and the PATH it needs.
        var located: (path: String, pathEnv: String)?
        /// The Claude that waits for the next question.
        var spare: WarmClaude?
        /// How many spares in a row ended soon after starting.
        var quickExits = 0
    }
    private static let shared = OSAllocatedUnfairLock(uncheckedState: Shared())

    // MARK: Asking

    static func fix(_ text: String) async throws -> FixResult {
        try FixPrompt.parse(await ask(FixPrompt.build(for: text)))
    }

    static func lookUp(_ word: String) async throws -> WordLookup {
        try WordLookup.parse(await ask(WordLookup.prompt(for: word)))
    }

    /// Sends one question and returns Claude's text answer.
    static func ask(_ prompt: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            var spare = takeSpare()
            if let old = spare, !isFresh(old) {
                old.stop()
                spare = nil
            }
            let claude = try spare ?? start()
            defer { claude.stop(); prewarm() }
            return try await claude.ask(prompt, timeout: FixPrompt.timeout)
        }.value
    }

    // MARK: The waiting Claude

    /// Whether a started Claude is waiting (Settings shows it).
    static var isReady: Bool { sparePID != nil }

    /// The waiting Claude's process id.
    static var sparePID: Int32? {
        shared.withLockUnchecked { $0.spare.flatMap { $0.isAlive ? $0.pid : nil } }
    }

    static func stopSpare() { takeSpare()?.stop() }

    private static func takeSpare() -> WarmClaude? {
        shared.withLockUnchecked { shared in
            defer { shared.spare = nil }
            return shared.spare
        }
    }

    private static func isFresh(_ claude: WarmClaude) -> Bool {
        claude.isAlive && claude.model == model && Date().timeIntervalSince(claude.started) < spareMaxAge
    }

    /// Starts a waiting Claude when there is none (or it is old, or for another model).
    static func prewarm() {
        guard keepWarm else { stopSpare(); return }
        Task.detached(priority: .utility) { refreshSpare() }
    }

    private static func refreshSpare() {
        let spare = shared.withLockUnchecked { $0.spare }
        if let spare, isFresh(spare) { return }
        guard let next = try? start() else { return }
        next.onExit = { [weak next] in if let next { spareExited(next) } }
        let old = shared.withLockUnchecked { shared in
            defer { shared.spare = next }
            return shared.spare
        }
        old?.stop()
    }

    /// The waiting Claude ended by itself (an update, a crash, a time-out): start another one.
    /// One that ends within 30 s of starting (say, not logged in) waits longer each time: 15 s, 30 s … 5 min.
    private static func spareExited(_ claude: WarmClaude) {
        let delay: Double? = shared.withLockUnchecked { shared in
            guard shared.spare === claude else { return nil } // used for a question, or already replaced
            shared.spare = nil
            // Failing by itself soon after starting backs off; being ended from outside (a signal) does not.
            let failedEarly = Date().timeIntervalSince(claude.started) < 30 && claude.failed
            shared.quickExits = failedEarly ? shared.quickExits + 1 : 0
            return failedEarly ? min(300, 15 * pow(2, Double(shared.quickExits - 1))) : 2
        }
        guard let delay else { return }
        claude.stop()
        guard keepWarm else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { refreshSpare() }
    }

    /// Ends waiting Claude processes left by an earlier Gloss: their parent is gone (parent id 1) and they
    /// carry exactly Gloss's flags. Claude does not quit when its input closes, so they would stay forever.
    static func endOrphans() {
        let flags = WarmClaude.arguments(model: "").filter { $0.hasPrefix("--") }
        for line in output(of: "/bin/ps", "-ww", "-axo", "pid=,ppid=,command=").split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3, let pid = Int32(parts[0]), parts[1] == "1", parts[2].contains("claude"),
                  flags.allSatisfy(parts[2].contains) else { continue }
            kill(pid, SIGTERM)
        }
    }

    // MARK: Starting

    private static func start() throws -> WarmClaude {
        let claude = try locate()
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = claude.pathEnv
        return try WarmClaude(executable: URL(fileURLWithPath: claude.path), model: model, environment: environment)
    }

    /// Finds `claude` with a login shell, the same way Terminal would.
    private static func locate() throws -> (path: String, pathEnv: String) {
        let isRunnable = FileManager.default.isExecutableFile(atPath:)
        if let known = override ?? shared.withLockUnchecked({ $0.located }), isRunnable(known.path) { return known }
        let lines = output(of: "/bin/zsh", "-lc", "command -v claude; echo \"$PATH\"").split(separator: "\n").map(String.init)
        guard lines.count >= 2, lines[0].hasPrefix("/"), isRunnable(lines[0]) else { throw Failure.notFound }
        let found = (path: lines[0], pathEnv: lines[lines.count - 1])
        shared.withLockUnchecked { $0.located = found }
        return found
    }

    /// What a command prints; empty when it cannot run.
    private static func output(of command: String, _ arguments: String...) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        defer { process.waitUntilExit() }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}

/// One `claude -p` in stream-json mode, started and waiting for a single question.
final class WarmClaude: @unchecked Sendable {
    let model: String
    let started = Date()
    /// Called when the process ends, for whatever reason.
    var onExit: (() -> Void)?
    private let process = Process()
    private let input = Pipe()
    private let output = AsyncStream.makeStream(of: Data.self)
    private let errors = OSAllocatedUnfairLock(initialState: "")

    var pid: Int32 { process.processIdentifier }
    var isAlive: Bool { process.isRunning }
    /// Ended by itself with an error (not by a signal).
    var failed: Bool { !process.isRunning && process.terminationReason == .exit && process.terminationStatus != 0 }

    static func arguments(model: String) -> [String] {
        ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
         "--setting-sources", "project", "--strict-mcp-config", "--tools", "",
         "--effort", "low", "--no-session-persistence", "--model", model]
    }

    init(executable: URL, model: String, environment: [String: String]) throws {
        self.model = model
        process.executableURL = executable
        process.arguments = Self.arguments(model: model)
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = input
        process.standardOutput = Self.pipe { [output] in output.continuation.yield($0) }
        process.standardError = Self.pipe { [errors] data in
            errors.withLock { $0 += String(decoding: data, as: UTF8.self) }
        }
        process.terminationHandler = { [weak self, output] _ in
            // The last output may still be on its way.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                output.continuation.finish()
                self?.onExit?()
            }
        }
        try process.run()
    }

    private static func pipe(_ receive: @escaping @Sendable (Data) -> Void) -> Pipe {
        let pipe = Pipe()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            // An empty read means the pipe reached its end (Claude exited). The handler must be removed then:
            // it is called again and again at end of file, which spins a CPU core.
            if data.isEmpty { handle.readabilityHandler = nil } else { receive(data) }
        }
        return pipe
    }

    private struct Reply: Decodable {
        var type: String?
        var subtype: String?
        var is_error: Bool?
        var result: String?
    }

    /// Sends the question and waits for Claude's result: the `{"type":"result", ...}` line.
    func ask(_ prompt: String, timeout: TimeInterval) async throws -> String {
        let question: [String: Any] = ["type": "user", "message": ["role": "user", "content": prompt]]
        let line = try JSONSerialization.data(withJSONObject: question) + Data("\n".utf8)
        guard (try? input.fileHandleForWriting.write(contentsOf: line)) != nil else {
            throw failure("Claude stopped before the question.")
        }
        let end = Date().addingTimeInterval(timeout)
        let timer = Task { [output] in
            try await Task.sleep(for: .seconds(timeout))
            output.continuation.finish()
        }
        defer { timer.cancel() }
        var buffer = Data()
        for await data in output.stream {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[..<newline]
                buffer = Data(buffer[(newline + 1)...])
                guard let reply = try? JSONDecoder().decode(Reply.self, from: line), reply.type == "result" else { continue }
                let text = reply.result ?? "", subtype = reply.subtype ?? "success"
                guard reply.is_error != true, subtype == "success" else {
                    throw ClaudeRunner.Failure.failed(text.isEmpty ? reply.subtype ?? "error" : text)
                }
                return text
            }
        }
        throw Date() < end ? failure("Claude ended without an answer.") : .timedOut
    }

    /// Claude's own error text, or `reason` when it gave none.
    private func failure(_ reason: String) -> ClaudeRunner.Failure {
        let text = errors.withLock { $0 }
        return .failed(text.isEmpty ? reason : text)
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
}
