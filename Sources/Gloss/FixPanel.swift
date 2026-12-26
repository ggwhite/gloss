import AppKit
import GlossCore
import SwiftUI

/// The state of Fix My English: the floating panel and the window's page each have one.
@MainActor
final class FixModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case copying
        case asking(String)
        case done(String, FixResult)
        case failed(String, needsPermission: Bool)
    }
    @Published var phase: Phase = .idle
    @Published var copied: String?
    /// The result of saving the mistakes to the vault; nil when nothing was saved.
    @Published private(set) var saved: VaultSaveReport?

    /// Writes to the vault one save at a time. See MECHANICS.md.
    private static let vaultQueue = DispatchQueue(label: "gloss.vault-writer")

    func start(_ phase: Phase) {
        self.phase = phase
        copied = nil
        saved = nil
    }

    /// Asks Claude to fix the text, then saves the mistakes to the vault when the setting is on.
    func fix(_ text: String, settings: AppSettings) async {
        start(.asking(text))
        do {
            let result = try await ClaudeRunner.fix(text)
            guard !Task.isCancelled else { return }
            phase = .done(text, result)
            guard settings.saveFixMistakes, !result.mistakes.isEmpty else { return }
            let root = Vault.resolve(settings.vaultPath)
            let day = Day(Date(), calendar: .current)
            let report = await withCheckedContinuation { done in
                Self.vaultQueue.async { done.resume(returning: VaultWriter.save(result, root: root, day: day)) }
            }
            if !Task.isCancelled { saved = report }
        } catch {
            if !Task.isCancelled { phase = .failed(error.localizedDescription, needsPermission: false) }
        }
    }
}

/// Fix My English inside the window: type or paste text, press Fix.
struct FixPage: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var fix = FixModel()
    @State private var text = ""
    @State private var task: Task<Void, Never>?

    private var input: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fix My English").font(.system(size: 26, weight: .bold))
            Text("Type or paste English here. In any other app, select text and press the shortcut instead.")
                .font(.callout).foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("e.g. He go to the office every mornings.")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5).padding(.vertical, 8)
                }
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 15))
                    .frame(minHeight: 110)
            }
            .padding(12)
            .glassCard(radius: 22, strength: 0.04)
            HStack {
                Spacer()
                Button(action: run) { Label("Fix", systemImage: "wand.and.stars") }
                    .buttonStyle(.mainPill)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(input.isEmpty)
            }
            FixView(model: fix, embedded: true, retry: run)
        }
        .page(width: 720)
    }

    private func run() {
        guard !input.isEmpty else { return }
        task?.cancel()
        task = Task { await fix.fix(input, settings: model.settings) }
    }
}

/// The text, its fixed versions and the mistakes, or what Gloss is waiting for.
struct FixView: View {
    @ObservedObject var model: FixModel
    /// Inside the main window: no header, no own glass panel.
    var embedded = false
    var close: () -> Void = {}
    var retry: () -> Void = {}
    @ObservedObject private var pronouncer = Pronouncer.shared

    var body: some View {
        if embedded {
            inner
        } else {
            inner
                .padding(18)
                .frame(width: 460)
                .fontDesign(.rounded)
                .glassGroup(spacing: 10)
                .glassCard(radius: 34, tint: Theme.accent, strength: 0.10)
        }
    }

    private var inner: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !embedded { panelHeader }
            phaseView
        }
    }

    private var panelHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .glass(Circle(), tint: Theme.violet, strength: 0.85)
            Text("Fix my English").font(.system(size: 16, weight: .bold))
            Spacer()
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(GlassCircleStyle(size: 26))
                .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var phaseView: some View {
        switch model.phase {
        case .idle where embedded:
            EmptyView()
        case .idle, .copying:
            ProgressView("Copying your selection…")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .glassCard(radius: 24, strength: 0.06)
        case .asking(let original):
            originalBox(original)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking Claude… (up to \(Int(FixPrompt.timeout)) s)").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        case .done(let original, let result):
            originalBox(original)
            resultBox(title: "Fixed", text: result.fixed, tint: Theme.good).appearIn(delay: 0.05)
            resultBox(title: "Shorter", text: result.short, tint: Theme.blue).appearIn(delay: 0.15)
            mistakes(result.mistakes).appearIn(delay: 0.25)
            if let saved = model.saved {
                Label(saved.summary, systemImage: saved.warnings.isEmpty ? "tray.and.arrow.down.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(saved.warnings.isEmpty ? .secondary : Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 4)
            }
        case .failed(let message, let needsPermission):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warn)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(14)
                .glassCard(radius: 24, tint: Theme.warn, strength: 0.1)
            HStack {
                if needsPermission {
                    Button("Open System Settings", action: Permissions.openAccessibilitySettings)
                        .buttonStyle(.mainPill)
                        .keyboardShortcut(.defaultAction)
                }
                Button("Try again", action: retry)
                    .buttonStyle(.pill)
            }
        }
    }

    private func originalBox(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.quote").foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassCard(radius: 22, strength: 0.04)
    }

    private func resultBox(title: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title.uppercased()).font(.caption2.weight(.heavy)).kerning(0.8).foregroundStyle(tint)
                Spacer()
                Button { pronouncer.say(text) } label: {
                    Label("Listen", systemImage: "speaker.wave.3.fill")
                        .symbolEffect(.variableColor.iterative.reversing, isActive: pronouncer.speaking == text)
                }
                .buttonStyle(.smallPill)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    model.copied = title
                } label: {
                    Label(model.copied == title ? "Copied" : "Copy", systemImage: model.copied == title ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(GlassPillStyle(tint: tint, prominent: true, compact: true))
            }
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .glassCard(radius: 24, tint: tint, strength: 0.10)
    }

    @ViewBuilder private func mistakes(_ items: [FixResult.Item]) -> some View {
        if items.isEmpty {
            Label("No mistakes found.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("MISTAKES").font(.caption2.weight(.heavy)).kerning(0.8).foregroundStyle(.secondary)
                ForEach(Array(items.enumerated()), id: \.offset) { i, m in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(m.from).strikethrough(color: Theme.bad).foregroundStyle(Theme.bad)
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                            Text(m.to).foregroundStyle(Theme.good).fontWeight(.semibold)
                            Spacer()
                            if !m.category.isEmpty {
                                Text("#\(m.category)")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .glass(Capsule(), tint: Theme.accent, strength: 0.15)
                            }
                        }
                        .font(.system(.callout, design: .monospaced))
                        Text(m.why_zh).font(.caption).foregroundStyle(.secondary)
                    }
                    if i < items.count - 1 { Divider().opacity(0.4) }
                }
            }
            .padding(12)
            .glassCard(radius: 24, strength: 0.04)
        }
    }
}

/// A borderless panel that can still take key focus (for Esc and the Copy buttons).
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Owns the floating panel and runs the copy → claude → show flow.
@MainActor
final class FixController {
    let model = FixModel()
    private let settings: AppSettings
    private var panel: NSPanel?
    private var task: Task<Void, Never>?

    init(settings: AppSettings) {
        self.settings = settings
    }

    func trigger() {
        task?.cancel()
        model.start(.copying)
        task = Task {
            do {
                let text = try await SelectionGrabber.copySelection()
                model.start(.asking(text))
                show()
                await model.fix(text, settings: settings)
                if !Task.isCancelled { panel?.setContentSize(panel?.contentView?.fittingSize ?? .zero) }
            } catch {
                let needsPermission = error as? SelectionGrabber.Failure == .noPermission
                if needsPermission { Permissions.requestAccessibility() }
                show()
                model.phase = .failed(error.localizedDescription, needsPermission: needsPermission)
            }
        }
    }

    func show() {
        if panel == nil {
            let p = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.appearance = Theme.darkAppearance
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.becomesKeyOnlyIfNeeded = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let host = NSHostingView(rootView: FixView(model: model, close: { [weak self] in self?.close() },
                                                       retry: { [weak self] in self?.close(); self?.trigger() })
                .trackWindowVisibility())
            host.sizingOptions = [.preferredContentSize]
            host.wantsLayer = true
            host.layer?.backgroundColor = .clear
            p.contentView = host
            panel = p
        }
        if let panel, !panel.isVisible { positionNearMouse(panel) }
        panel?.orderFrontRegardless()
        panel?.makeKey()
    }

    func close() {
        task?.cancel()
        panel?.orderOut(nil)
    }

    private func positionNearMouse(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { p.center(); return }
        let size = p.frame.size
        var origin = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - size.height - 20)
        origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
        origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
        p.setFrameOrigin(origin)
    }
}
