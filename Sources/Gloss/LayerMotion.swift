import AppKit
import QuartzCore
import SwiftUI

// Continuous decoration run by Core Animation in the window server, so Gloss itself spends no CPU on it
// (SwiftUI timelines re-ran the view graph 10–20 times a second). Paused while the window isn't in use.

/// The violet wash with its glows (`Glow.all`) drifting on slow loops.
struct LayerWash: NSViewRepresentable {
    var running: Bool

    func makeNSView(context: Context) -> WashView { WashView() }
    func updateNSView(_ v: WashView, context: Context) { v.setRunning(running) }

    final class WashView: NSView {
        private let base = CAGradientLayer()
        private let glows = Glow.all.map { glow in
            let layer = CAGradientLayer()
            layer.type = .radial
            layer.colors = [NSColor(glow.color).cgColor, NSColor(glow.color).withAlphaComponent(0).cgColor]
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
            layer.bounds = CGRect(x: 0, y: 0, width: glow.radius * 2, height: glow.radius * 2)
            return layer
        }
        private var running = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let root = CALayer()
            layer = root
            base.colors = [NSColor(Glow.top).cgColor, NSColor(Glow.bottom).cgColor]
            base.startPoint = CGPoint(x: 0, y: 1)
            base.endPoint = CGPoint(x: 1, y: 0)
            ([base] + glows).forEach(root.addSublayer)
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            base.frame = bounds
            for (glow, layer) in zip(Glow.all, glows) {
                let size = CGSize(width: bounds.width * glow.drift.width * 2, height: bounds.height * glow.drift.height * 2)
                // Layers count y from the bottom.
                let centre = CGPoint(x: bounds.width * glow.centre.x, y: bounds.height * (1 - glow.centre.y))
                layer.position = centre
                let drift = CAKeyframeAnimation(keyPath: "position")
                drift.path = CGPath(ellipseIn: CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2,
                                                      width: size.width, height: size.height), transform: nil)
                drift.duration = glow.period
                drift.repeatCount = .infinity
                drift.calculationMode = .paced
                layer.add(drift, forKey: "drift")
            }
            CATransaction.commit()
            applySpeed()
        }

        func setRunning(_ on: Bool) {
            running = on
            applySpeed()
        }

        /// Pausing keeps the glows where they are (speed 0), so nothing is drawn while hidden.
        private func applySpeed() {
            guard let root = layer else { return }
            if running, root.speed == 0 {
                let paused = root.timeOffset
                root.speed = 1
                root.timeOffset = 0
                root.beginTime = 0
                root.beginTime = root.convertTime(CACurrentMediaTime(), from: nil) - paused
            } else if !running, root.speed != 0 {
                let now = root.convertTime(CACurrentMediaTime(), from: nil)
                root.speed = 0
                root.timeOffset = now
            }
        }
    }
}

/// The app icon bobbing gently up and down (4.8 s loop), drawn once as an image.
struct FloatingAppIcon: View {
    var size: CGFloat
    @Environment(\.windowVisible) private var visible
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        LayerBob(image: AppIconView.image(size: size), running: visible && !reduce)
            .frame(width: size, height: size)
    }
}

private struct LayerBob: NSViewRepresentable {
    var image: NSImage
    var running: Bool

    func makeNSView(context: Context) -> BobView { BobView(image: image) }
    func updateNSView(_ v: BobView, context: Context) { v.setRunning(running) }

    final class BobView: NSView {
        private let content = CALayer()

        init(image: NSImage) {
            super.init(frame: .zero)
            wantsLayer = true
            layer = CALayer()
            layer?.masksToBounds = false
            content.contents = image
            content.contentsGravity = .resizeAspect
            layer?.addSublayer(content)
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.frame = bounds
            content.contentsScale = window?.backingScaleFactor ?? 2
            CATransaction.commit()
        }

        func setRunning(_ on: Bool) {
            if on {
                guard content.animation(forKey: "bob") == nil else { return }
                let a = CABasicAnimation(keyPath: "transform.translation.y")
                a.fromValue = -3
                a.toValue = 3
                a.duration = 2.4
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                content.add(a, forKey: "bob")
            } else {
                content.removeAnimation(forKey: "bob")
            }
        }
    }
}
