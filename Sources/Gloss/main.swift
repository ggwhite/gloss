import AppKit

let arguments = CommandLine.arguments

func value(after flag: String) -> String? {
    guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

MainActor.assumeIsolated {
    if arguments.contains("--fill-examples") {
        Harness.run { await Harness.fillExamples() }
    } else if arguments.contains("--claude-check") {
        let model = value(after: "--claude-check").flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "haiku"
        Harness.run { await Harness.claudeCheck(model: model) }
    } else if arguments.contains("--cpu-check") {
        Harness.run { await SelfTest.runCPUCheck() }
    } else if let folder = value(after: "--record"), let scene = value(after: "--scene") {
        Harness.run { await Recorder.run(folder: folder, scene: scene) }
    } else if let path = value(after: "--render-icon") {
        exit(IconRenderer.run(to: path))
    } else if let path = value(after: "--screenshot") {
        let page = value(after: "--page").flatMap(Page.init), height = value(after: "--height").flatMap(Double.init)
        Harness.run { await Harness.screenshot(to: path, page: page, height: height ?? 760) }
    } else if let path = value(after: "--self-test") {
        Harness.run { await SelfTest.run(to: path) }
    } else {
        PopoverInspector.outputPath = value(after: "--inspect-popover")
        GlossApp.main()
    }
}
