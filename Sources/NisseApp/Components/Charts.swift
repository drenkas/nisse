import SwiftUI

/// Smooth sparkline path. Control points share the y of their endpoints, so
/// the curve never overshoots the real samples.
struct SparklineShape: Shape {
    let values: [Double]
    let ceiling: Double
    /// Closes the path along the bottom edge for area fills.
    var isArea = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Fewer than two samples draws a flat line at the known value.
        let samples = values.count > 1 ? values : Array(repeating: values.first ?? 0, count: 2)
        let step = rect.width / CGFloat(samples.count - 1)
        let points = samples.enumerated().map { index, value in
            let ratio = ceiling > 0 && value.isFinite ? min(max(value / ceiling, 0), 1) : 0
            return CGPoint(x: rect.minX + CGFloat(index) * step, y: rect.maxY - rect.height * ratio)
        }

        path.move(to: points[0])
        for (previous, point) in zip(points, points.dropFirst()) {
            let middle = (previous.x + point.x) / 2
            path.addCurve(
                to: point,
                control1: CGPoint(x: middle, y: previous.y),
                control2: CGPoint(x: middle, y: point.y)
            )
        }
        if isArea {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

/// Stroked sparkline with an optional gradient fill below.
struct Sparkline: View {
    let values: [Double]
    let ceiling: Double
    let color: Color
    var isFilled = true

    var body: some View {
        ZStack {
            if isFilled {
                SparklineShape(values: values, ceiling: ceiling, isArea: true)
                    .fill(LinearGradient(
                        colors: [color.opacity(0.32), color.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
            }
            SparklineShape(values: values, ceiling: ceiling)
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        // Room for the stroke at the extremes.
        .padding(.vertical, 1)
    }
}

/// One vertical bar per core, drawn in a single pass.
struct CoreBars: View {
    let loads: [Double]

    var body: some View {
        Canvas { context, size in
            guard !loads.isEmpty else { return }
            let count = CGFloat(loads.count)
            let gap: CGFloat = loads.count > 16 ? 1.5 : loads.count > 10 ? 2 : 3
            let width = max((size.width - gap * (count - 1)) / count, 1)
            let radius = min(width / 3, 2)

            for (index, load) in loads.enumerated() {
                let ratio = load.isFinite ? min(max(load / 100, 0), 1) : 0
                let height = max(size.height * ratio, 2)
                let rect = CGRect(
                    x: CGFloat(index) * (width + gap),
                    y: size.height - height,
                    width: width,
                    height: height
                )
                let color = Theme.loadColor(load)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: radius),
                    with: .linearGradient(
                        Gradient(colors: [color, color.opacity(0.6)]),
                        startPoint: CGPoint(x: rect.midX, y: rect.minY),
                        endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                    )
                )
            }
        }
    }
}

/// Horizontal capacity bar with an optional soft glow.
struct CapacityBar: View {
    let percent: Double
    let colors: [Color]
    var glow: Color?

    var body: some View {
        GeometryReader { proxy in
            let ratio = percent.isFinite ? min(max(percent / 100, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                if ratio > 0 {
                    Capsule()
                        .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(proxy.size.width * ratio, proxy.size.height))
                        .shadow(color: glow?.opacity(0.45) ?? .clear, radius: 4)
                }
            }
        }
        .frame(height: 8)
    }
}
