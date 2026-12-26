import AppKit
import GlossCore
import SwiftUI

/// `--record <folder> --scene <name>`: plays a scripted scene off-screen with the made-up demo deck and
/// writes frame-0000.tiff… plus times.txt (milliseconds since the start of each frame), for the README's
/// animated pictures (scripts/record-demos.sh). One snapshot takes 20–190 ms (mostly drawing blurred
/// shadows on the CPU), so the whole scene runs `timeScale` times slower (`Motion.timeScale`: animations,
/// pauses, the drifting wash and the script) and times.txt holds scene time: the result plays at true
/// speed with `fps` frames a second.
@MainActor
enum Recorder {
    static let fps = 30
    static let timeScale: Double = 4

    struct Scene {
        var size: CGSize
        /// Snapshot pixels per point, whatever the display: the README shows the 1000 pt window at 820 px,
        /// and fewer pixels make each snapshot quicker.
        var scale: CGFloat = 1
        var duration: Double
        var view: AnyView
        /// (seconds from start, action)
        var script: [(Double, () -> Void)]
    }

    static func run(folder: String, scene name: String) async -> Int32 {
        Motion.timeScale = timeScale
        guard let scene = makeScene(name) else { print("unknown scene \(name)"); return 2 }
        let window = Harness.show(scene.view, size: scene.size), host = window.contentView!
        window.makeKey()

        var pending = scene.script.sorted { $0.0 < $1.0 }[...]
        let start = Date()
        var times: [String] = []
        var nextFrame = 0.0, elapsed = 0.0
        // Checks often and snaps as soon as a frame is due: a slow snapshot then delays only the next one,
        // where a timer at the frame rate would skip a whole tick.
        while elapsed < scene.duration {
            await Harness.wait(0.005)
            elapsed = Date().timeIntervalSince(start) / timeScale // scene time
            while let (time, action) = pending.first, time <= elapsed {
                pending.removeFirst()
                action()
            }
            guard elapsed >= nextFrame || elapsed >= scene.duration else { continue }
            nextFrame = max(nextFrame + 1 / Double(fps), elapsed - 1 / Double(fps)) // catch up one late frame, no more
            host.layoutSubtreeIfNeeded()
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(scene.size.width * scene.scale),
                                             pixelsHigh: Int(scene.size.height * scene.scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else { continue }
            rep.size = scene.size
            host.cacheDisplay(in: host.bounds, to: rep)
            Harness.write(rep.tiffRepresentation, to: folder + String(format: "/frame-%04d.tiff", times.count))
            times.append(String(Int(elapsed * 1000)))
        }
        Harness.write(Data((times.joined(separator: "\n") + "\n").utf8), to: folder + "/times.txt")
        print("Wrote \(times.count) frames over \(String(format: "%.1f", elapsed)) s of scene time to \(folder)")
        return 0
    }

    private typealias Script = [(Double, () -> Void)]

    /// Types `text` into the model one letter at a time, starting at `at` seconds.
    private static func typing(_ text: String, into model: AppModel, at start: Double, every pause: Double = 0.11) -> Script {
        text.indices.enumerated().map { i, end in
            (start + Double(i) * pause, { model.answer = String(text[...end]) })
        }
    }

    /// A scene in a popover-shaped frame with the violet wash, as the menu bar shows it.
    private static func popover<V: View>(_ view: V, height: CGFloat, duration: Double, script: Script = []) -> Scene {
        Scene(size: CGSize(width: HomeView.width + 48, height: height), duration: duration,
              view: AnyView(view.popoverChrome()
                .padding(24)
                // Fill the whole frame: the popover keeps its own height, which may be less than the frame.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(AuroraBackdrop())),
              script: script)
    }

    private static func makeScene(_ name: String) -> Scene? {
        switch name {
        case "quiz": quizScene()
        case "overview": overviewScene()
        case "fix": fixScene()
        case "window": windowScene()
        case "practice": practiceScene()
        default: nil
        }
    }

    private static func quizScene() -> Scene {
        let model = Harness.demoModel()
        model.openQuiz()
        let submit = { model.submit() }
        var script = typing("flumbrance", into: model, at: 0.6)
        script.append((1.85, submit))                        // right → sparks, then the next card slides in
        script += typing("quintivel", into: model, at: 3.2)
        script.append((4.4, submit))                         // wrong → shake, right spelling, hint, copy drill
        script += typing("quintaval", into: model, at: 6.0)  // a copy with a mistake: red boxes, shake
        script.append((7.1, submit))
        for start in [7.5, 8.8, 10.1] {                      // three right copies fill the dots
            script += typing("quintavel", into: model, at: start, every: 0.09)
            script.append((start + 0.95, submit))
        }
        script += typing("zorbitude", into: model, at: 12.0) // the next card came by itself
        script.append((13.2, submit))
        return popover(QuizView().environmentObject(model), height: 660, duration: 14.6, script: script)
    }

    private static func overviewScene() -> Scene {
        let model = Harness.demoModelWithHistory()
        model.settings.welcomeDone = true
        return popover(HomeView(startQuiz: {}).environmentObject(model), height: 900, duration: 3.4)
    }

    private static func fixScene() -> Scene {
        let fix = FixModel()
        fix.phase = .copying
        let text = "I want check the flumberance of this server."
        let size = CGSize(width: 508, height: 600)
        return Scene(size: size, duration: 5.0,
                     view: AnyView(FixView(model: fix).padding(24).frame(width: size.width, height: size.height, alignment: .top)
                        .background(AuroraBackdrop())),
                     script: [
                        (0.7, { withAnimation(Motion.spring.scaled) { fix.phase = .asking(text) } }),
                        (2.2, { withAnimation(Motion.spring.scaled) { fix.phase = .done(text, Harness.sampleFix) } }),
                        (3.9, { fix.copied = "Fixed" }),
                     ])
    }

    private static func windowScene() -> Scene {
        let model = Harness.demoModelWithHistory(), nav = Navigator()
        let visits: [(Double, Page)] = [(1.6, .quiz), (3.4, .stats), (5.6, .fix), (7.0, .settings), (8.6, .overview)]
        return mainWindow(model, nav, duration: 10.4, script: visits.map { time, page in
            (time, { withAnimation(Motion.spring.scaled) { nav.page = page } })
        })
    }

    /// Finishes the day's cards, then picks "Hardest 10" and answers one.
    private static func practiceScene() -> Scene {
        let model = Harness.demoModelWithHistory(), nav = Navigator()
        Harness.answerAll(model)
        nav.page = .quiz
        var script: Script = [(1.6, { model.startPractice(.hardest) })]
        if let word = Practice.pick(.hardest, from: model.entries, states: model.state.cards, today: model.today,
                                    calendar: model.calendar, seed: 1).first?.word {
            script += typing(word, into: model, at: 2.6)
            script.append((2.9 + Double(word.count) * 0.11, { model.submit() }))
        }
        return mainWindow(model, nav, duration: 5.6, script: script)
    }

    private static func mainWindow(_ model: AppModel, _ nav: Navigator, duration: Double, script: Script) -> Scene {
        model.settings.welcomeDone = true
        return Scene(size: CGSize(width: 1000, height: 700), scale: 0.82, duration: duration,
                     view: AnyView(MainWindowView().environmentObject(model).environmentObject(nav)
                        .frame(width: 1000, height: 700)
                        .background(Theme.wash) // still background: a drifting one makes every frame differ (big file)
                        .background(Theme.navy)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))),
                     script: script)
    }
}
