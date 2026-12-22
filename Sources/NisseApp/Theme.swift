import SwiftUI

/// Visual constants for the always-dark popover.
enum Theme {
    static let popoverWidth: CGFloat = 360
    static let canvasPadding: CGFloat = 14
    static let gridSpacing: CGFloat = 10
    static let cardPadding: CGFloat = 12
    static let cardRadius: CGFloat = 12
    /// Shared height of the chart, bar or subtitle band in the grid cards.
    static let chartHeight: CGFloat = 28

    static let cardFill = Color.white.opacity(0.055)
    static let cardStroke = Color.white.opacity(0.09)
    static let pillFill = Color.white.opacity(0.08)
    static let track = Color.white.opacity(0.09)

    static let textPrimary = Color.white.opacity(0.95)
    static let textSecondary = Color.white.opacity(0.70)
    static let textTertiary = Color.white.opacity(0.50)

    static let green = Color(red: 0.33, green: 0.78, blue: 0.58)
    static let mint = Color(red: 0.36, green: 0.82, blue: 0.62)
    static let amber = Color(red: 0.91, green: 0.65, blue: 0.38)
    static let cream = Color(red: 0.93, green: 0.81, blue: 0.51)
    static let coral = Color(red: 1.00, green: 0.47, blue: 0.43)
    static let blue = Color(red: 0.36, green: 0.58, blue: 0.90)
    static let cyan = Color(red: 0.30, green: 0.68, blue: 0.95)
    static let silver = Color(red: 0.82, green: 0.76, blue: 0.68)

    static let labelFont = Font.system(size: 12, weight: .medium)
    static let pillFont = Font.system(size: 11, weight: .medium)
    static let captionFont = Font.system(size: 11.5)
    static let valueFont = Font.system(size: 21, weight: .semibold, design: .rounded)

    /// Continuous load ramp: blue -> teal -> mint -> amber -> red.
    static func loadColor(_ percent: Double) -> Color {
        let stops: [(at: Double, red: Double, green: Double, blue: Double)] = [
            (0, 0.29, 0.56, 0.89),
            (25, 0.25, 0.69, 0.75),
            (50, 0.35, 0.79, 0.57),
            (75, 0.94, 0.70, 0.34),
            (100, 0.95, 0.38, 0.35)
        ]
        let load = percent.isFinite ? min(max(percent, 0), 100) : 0
        let upper = stops.firstIndex { $0.at >= load } ?? stops.count - 1
        guard upper > 0 else {
            return Color(red: stops[0].red, green: stops[0].green, blue: stops[0].blue)
        }
        let low = stops[upper - 1]
        let high = stops[upper]
        let t = (load - low.at) / (high.at - low.at)
        return Color(
            red: low.red + (high.red - low.red) * t,
            green: low.green + (high.green - low.green) * t,
            blue: low.blue + (high.blue - low.blue) * t
        )
    }
}
