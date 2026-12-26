import AppKit
import AVFoundation
import GlossCore
import Combine
import SwiftUI

/// Says English words aloud with the most natural installed voice (on the Mac, no network).
@MainActor
final class Pronouncer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Pronouncer()

    /// Speech speed as a share of the system default. See MECHANICS.md.
    static let rateFactor: Float = 0.9
    /// The voice id from Settings; empty picks the best one. Set by AppSettings.
    nonisolated(unsafe) static var chosenVoice = ""
    /// System Settings → Accessibility → Spoken Content, where voices are downloaded.
    static let voicesSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!

    /// English voices worth offering, best first. Read again when Gloss becomes active
    /// (a voice downloaded meanwhile shows up).
    @Published private(set) var voices: [VoiceInfo] = []
    private var systemVoices: [String: AVSpeechSynthesisVoice] = [:]

    private let synth = AVSpeechSynthesizer()
    /// Screenshot and self-test record what would be said instead of making a sound.
    var muted = false
    private(set) var lastSpoken: String?
    private(set) var spokenCount = 0
    /// The text being spoken now; speaker buttons animate while it matches.
    @Published private(set) var speaking: String?

    override init() {
        super.init()
        synth.delegate = self
        reloadVoices()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Pronouncer.shared.reloadVoices() }
        }
    }

    /// Reads the installed voices again. Listing them takes about 65 ms, so it happens in the background.
    func reloadVoices() {
        Task.detached(priority: .userInitiated) {
            let found = Self.installedVoices()
            await MainActor.run { self.use(found) }
        }
    }

    /// Reads the voices at once, when they are needed before the background reading is done.
    func loadVoicesNow() {
        if systemVoices.isEmpty { use(Self.installedVoices()) }
    }

    private typealias Installed = (ranked: [VoiceInfo], byID: [String: AVSpeechSynthesisVoice])

    private nonisolated static func installedVoices() -> Installed {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let infos = all.map { v in
            VoiceInfo(id: v.identifier, name: v.name, language: v.language,
                      quality: v.quality == .premium ? .premium : v.quality == .enhanced ? .enhanced : .standard,
                      novelty: !v.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice]))
        }
        return (VoicePicker.ranked(infos), Dictionary(all.map { ($0.identifier, $0) }) { $1 })
    }

    private func use(_ found: Installed) {
        systemVoices = found.byID
        if found.ranked != voices { voices = found.ranked }
    }

    /// The voice Gloss speaks with now.
    var current: VoiceInfo? { VoicePicker.pick(voices, chosen: Self.chosenVoice) }
    /// True when only Standard (compressed, robotic) voices are installed.
    var needsBetterVoice: Bool { VoicePicker.needsBetterVoice(voices) }

    func say(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        lastSpoken = t
        spokenCount += 1
        guard !muted else { return }
        loadVoicesNow()
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: t)
        u.voice = current.flatMap { systemVoices[$0.id] } ?? AVSpeechSynthesisVoice(language: "en-US")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Self.rateFactor
        speaking = t
        synth.speak(u)
    }

    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { ended(utterance) }
    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { ended(utterance) }

    private nonisolated func ended(_ utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        Task { @MainActor in if self.speaking == text { self.speaking = nil } }
    }
}

/// A round speaker button that ripples while its text is being spoken.
@MainActor
struct SpeakerButton: View {
    let text: String
    var size: CGFloat = 30
    @ObservedObject private var pronouncer = Pronouncer.shared

    var body: some View {
        Button { pronouncer.say(text) } label: {
            Image(systemName: "speaker.wave.3.fill")
                .symbolEffect(.variableColor.iterative.reversing, isActive: pronouncer.speaking == text)
        }
        .buttonStyle(GlassCircleStyle(size: size))
        .help("Hear “\(text)”")
        .accessibilityLabel("Pronounce")
    }
}
