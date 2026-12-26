import AppKit

/// `--inspect-popover <file.txt>`: opens the menu bar popover invisibly (alpha 0), writes its window
/// and view structure plus a PNG beside the file, then quits. Used to fix the popover's shape.
/// `--switch-quiz` also notes the window's frame before, during and after the quiz.
@MainActor
enum PopoverInspector {
    static var outputPath: String?

    static func start() {
        guard let path = outputPath else { return }
        let hiding = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                if let window = note.object as? NSWindow, !isStatusBar(window) { window.alphaValue = 0 }
            }
        }
        Task {
            await Harness.wait(1)
            guard let button = NSApp.windows.filter(isStatusBar).lazy.compactMap({ statusButton(in: $0.contentView) }).first else {
                Harness.write(Data("no status button".utf8), to: path)
                exit(1)
            }
            button.performClick(nil)
            var report = ""
            @MainActor func note(_ label: String, after seconds: Double) async {
                await Harness.wait(seconds)
                guard let popover = NSApp.windows.first(where: { "\(type(of: $0))".contains("MenuBarExtra") }) else { return }
                report += "\(label) frame=\(popover.frame) top=\(popover.frame.maxY)\n"
            }
            if CommandLine.arguments.contains("--switch-quiz") {
                await note("OVERVIEW", after: 0.8)
                AppDelegate.current?.model.showingQuiz = true
                await note("QUIZ    ", after: 1.2)
                AppDelegate.current?.model.showingQuiz = false
                await note("BACK    ", after: 1.2)
                await Harness.wait(0.4)
            } else {
                await Harness.wait(1)
            }
            NotificationCenter.default.removeObserver(hiding)
            for window in NSApp.windows where window.isVisible {
                report += "WINDOW \(type(of: window)) frame=\(window.frame) opaque=\(window.isOpaque) bg=\(String(describing: window.backgroundColor)) style=\(window.styleMask.rawValue) shadow=\(window.hasShadow) level=\(window.level.rawValue)\n"
                if let frameView = window.contentView?.superview { describe(frameView, depth: 1, into: &report) }
                if !isStatusBar(window), let content = window.contentView {
                    window.alphaValue = 1
                    Harness.write(Harness.picture(of: content)?.representation(using: .png, properties: [:]), to: path + ".png")
                    window.alphaValue = 0
                }
            }
            Harness.write(Data(report.utf8), to: path)
            exit(0)
        }
    }

    private static func isStatusBar(_ window: NSWindow) -> Bool { "\(type(of: window))".contains("StatusBar") }

    private static func statusButton(in view: NSView?) -> NSStatusBarButton? {
        view as? NSStatusBarButton ?? view?.subviews.lazy.compactMap(statusButton).first
    }

    private static func describe(_ view: NSView, depth: Int, into report: inout String) {
        guard depth < 7 else { return }
        let layer = view.layer.map { " layer.corner=\($0.cornerRadius) masks=\($0.masksToBounds)" } ?? ""
        report += String(repeating: "  ", count: depth) + "\(type(of: view)) frame=\(view.frame) hidden=\(view.isHidden)\(layer)\n"
        for subview in view.subviews { describe(subview, depth: depth + 1, into: &report) }
    }
}
