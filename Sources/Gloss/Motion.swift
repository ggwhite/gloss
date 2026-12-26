import SwiftUI

// Shared motion. Every effect checks Reduce Motion (System Settings → Accessibility → Display).
// Timings are in MECHANICS.md ("Motion").

enum Motion {
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.78)
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.72)
    /// Delay between tiles that fade in one after another.
    static let stagger: Double = 0.06

    /// How many times slower everything that moves runs: 1 in the app. `--record` raises it, so the slow
    /// off-screen snapshots still catch many frames, then plays the frames back sped up (see Recorder).
    /// Every animation (`.scaled`), timed pause (`seconds(_:)`) and TimelineView clock (`clock(_:)`) reads it.
    static var timeScale: Double = 1

    /// `t` seconds of the app's timing, stretched by `timeScale`.
    static func seconds(_ t: Double) -> Double { t * timeScale }

    /// A TimelineView date as seconds on the stretched clock, so drifting decoration slows down too.
    static func clock(_ date: Date) -> Double { date.timeIntervalSinceReferenceDate / timeScale }
}

extension Animation {
    /// This animation (delay included) slowed by `Motion.timeScale`; unchanged in the app.
    var scaled: Animation { Motion.timeScale == 1 ? self : speed(1 / Motion.timeScale) }
}

/// Fades and slides a view in when it appears, after `delay` seconds.
struct AppearIn: ViewModifier {
    var delay: Double = 0
    var offset: CGFloat = 14
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduce ? 1 : 0)
            .offset(y: shown || reduce ? 0 : offset)
            .scaleEffect(shown || reduce ? 1 : 0.97, anchor: .top)
            .onAppear {
                guard !reduce else { return }
                withAnimation(Motion.spring.delay(delay).scaled) { shown = true }
            }
    }
}

/// Shakes sideways once each time `trigger` changes (a wrong answer).
struct Shake: GeometryEffect {
    var amount: CGFloat = 9
    var shakes: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: amount * sin(animatableData * .pi * shakes * 2), y: 0))
    }
}

/// Lifts a card a little under the mouse pointer.
struct HoverLift: ViewModifier {
    var radius: CGFloat = 18
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering && !reduce ? 1.015 : 1)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(hovering ? 0.22 : 0), lineWidth: 1)
            )
            .shadow(color: Theme.accent.opacity(hovering ? 0.35 : 0), radius: hovering ? 16 : 0, y: hovering ? 6 : 0)
            .onHover { h in withAnimation(Motion.snappy.scaled) { hovering = h } }
    }
}

/// A burst of small sparks around the card for a right answer.
struct SparkBurst: View {
    var colors: [Color] = [Theme.good, Theme.link, Theme.violet, Theme.warn]
    @State private var fly = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    private let count = 16

    var body: some View {
        ZStack {
            ForEach(0..<count, id: \.self) { i in
                let angle = Double(i) / Double(count) * 2 * .pi + 0.2
                let distance: CGFloat = i.isMultiple(of: 2) ? 120 : 84
                Group {
                    if i.isMultiple(of: 3) {
                        Image(systemName: "sparkle").font(.system(size: 13, weight: .bold))
                    } else {
                        Circle().frame(width: 7, height: 7)
                    }
                }
                .foregroundStyle(colors[i % colors.count])
                .offset(x: fly ? cos(angle) * distance : 0, y: fly ? sin(angle) * distance * 0.6 : 0)
                .scaleEffect(fly ? 0.4 : 1.1)
                .opacity(fly ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            guard !reduce else { fly = true; return }
            withAnimation(.easeOut(duration: 0.85).scaled) { fly = true }
        }
    }
}

/// A number that rolls up from 0 when it first appears, and rolls between values after that.
struct RollingNumber: View {
    var value: Int
    var font: Font
    var color: Color = .primary
    var delay: Double = 0
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Text("\(shown || reduce ? value : 0)")
            .font(font)
            .monospacedDigit()
            .foregroundStyle(color)
            .contentTransition(.numericText(value: Double(shown ? value : 0)))
            .animation(Motion.spring.scaled, value: value)
            .onAppear {
                guard !reduce else { return }
                withAnimation(.easeOut(duration: 0.8).delay(delay).scaled) { shown = true }
            }
    }
}

/// The violet wash, with its glows drifting slowly. It stands still while its window is hidden or in the background.
struct AnimatedWash: View {
    /// Redraws per second in screenshots and recordings. See MECHANICS.md ("Motion").
    static let fps: Double = 10

    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.windowVisible) private var visible
    @Environment(\.simulatedGlass) private var offscreen

    var body: some View {
        if reduce {
            Theme.wash
        } else if !offscreen {
            // Real windows: Core Animation drifts the glows, at no CPU cost to Gloss.
            LayerWash(running: visible)
        } else {
            // Screenshots and recordings draw frame by frame off-screen, which needs the SwiftUI version.
            TimelineView(.animation(minimumInterval: 1 / Self.fps, paused: !visible)) { context in
                Theme.wash(glows: Glow.all.map { glow in
                    let angle = Motion.clock(context.date) / glow.period * 2 * .pi
                    let centre = UnitPoint(x: glow.centre.x + glow.drift.width * cos(angle),
                                           y: glow.centre.y + glow.drift.height * sin(angle))
                    return (glow.color, centre, glow.radius)
                })
            }
        }
    }
}

extension View {
    func appearIn(delay: Double = 0, offset: CGFloat = 14) -> some View { modifier(AppearIn(delay: delay, offset: offset)) }
    func hoverLift(radius: CGFloat = 18) -> some View { modifier(HoverLift(radius: radius)) }
}
