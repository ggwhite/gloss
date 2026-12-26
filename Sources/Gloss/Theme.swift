import AppKit
import SwiftUI

/// The dark blue-violet palette used everywhere. See MECHANICS.md ("Look").
enum Theme {
    /// Main accent: blue-violet.
    static let accent = Color(red: 0.49, green: 0.44, blue: 1.00)
    static let blue = Color(red: 0.33, green: 0.58, blue: 1.00)
    static let violet = Color(red: 0.69, green: 0.42, blue: 1.00)
    /// Right answers: cool mint, so it sits well with blue.
    static let good = Color(red: 0.38, green: 0.92, blue: 0.84)
    /// Wrong answers and the due badge: rose.
    static let bad = Color(red: 1.00, green: 0.40, blue: 0.62)
    /// Hints and warnings: soft amber.
    static let warn = Color(red: 1.00, green: 0.74, blue: 0.42)

    static let navy = Color(red: 0.05, green: 0.06, blue: 0.17)
    static let plum = Color(red: 0.14, green: 0.07, blue: 0.29)

    /// Text buttons inside tiles ("Start", "Open Stats").
    static let link = Color(red: 0.47, green: 0.78, blue: 1.00)

    /// The tone laid over window and popover glass: deep indigo into violet, with a glow at the bottom right.
    static var wash: some View {
        wash(glows: [(Glow.violet, .bottomTrailing, 420), (Glow.blue.opacity(0.25), .topLeading, 320)])
    }

    static func wash(glows: [(color: Color, centre: UnitPoint, radius: CGFloat)]) -> some View {
        ZStack {
            LinearGradient.diagonal(Glow.top, Glow.bottom)
            ForEach(glows.indices, id: \.self) { i in
                RadialGradient(colors: [glows[i].color, .clear], center: glows[i].centre, startRadius: 0, endRadius: glows[i].radius)
            }
        }
    }

    static let darkAppearance = NSAppearance(named: .darkAqua)

    /// Corner radius of the menu bar popover window. See MECHANICS.md ("Look").
    static let popoverRadius: CGFloat = 22
}

/// One soft light of the wash, circling slowly around its centre (as a share of the window).
struct Glow {
    static let top = Color(red: 0.07, green: 0.06, blue: 0.24).opacity(0.86)
    static let bottom = Color(red: 0.26, green: 0.10, blue: 0.55).opacity(0.80)
    static let violet = Color(red: 0.55, green: 0.25, blue: 0.95).opacity(0.45)
    static let blue = Color(red: 0.20, green: 0.35, blue: 0.95)

    var color: Color
    var radius: CGFloat
    var centre: UnitPoint
    var drift: CGSize
    /// Seconds for one round.
    var period: Double

    static let all = [
        Glow(color: violet, radius: 440, centre: UnitPoint(x: 0.85, y: 0.90), drift: CGSize(width: 0.12, height: 0.08), period: 24),
        Glow(color: blue.opacity(0.28), radius: 340, centre: UnitPoint(x: 0.12, y: 0.10), drift: CGSize(width: 0.10, height: 0.08), period: 30),
        Glow(color: Color(red: 0.30, green: 0.85, blue: 0.85).opacity(0.10), radius: 300, centre: UnitPoint(x: 0.5, y: 0.45),
             drift: CGSize(width: 0.3, height: 0.2), period: 36),
    ]
}

extension ShapeStyle where Self == LinearGradient {
    static func down(_ colors: Color..., to end: UnitPoint = .bottom) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .top, endPoint: end)
    }

    static func across(_ colors: Color...) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }

    static func diagonal(_ colors: Color...) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
