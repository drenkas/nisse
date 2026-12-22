import SwiftUI

/// Shared translucent card surface.
struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        content
            .padding(Theme.cardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.cardFill, in: shape)
            .overlay { shape.strokeBorder(Theme.cardStroke, lineWidth: 0.5) }
    }
}

extension View {
    func cardSurface() -> some View {
        modifier(CardSurface())
    }
}

/// Small translucent badge used in the header and card corners.
struct Pill: View {
    let text: String
    var tint: Color?
    var isFlexible = false

    var body: some View {
        Text(text)
            .font(Theme.pillFont)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: !isFlexible, vertical: true)
            .foregroundStyle(tint ?? Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                tint?.opacity(0.16) ?? Theme.pillFill,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
    }
}

/// Icon, title and trailing pill shared by every telemetry card.
struct CardHeader: View {
    let icon: String
    let tint: Color
    let title: String
    let pill: String
    var pillTint: Color?
    var isBusy = false

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 15)
                .padding(.trailing, 5)
            Text(title)
                .font(Theme.labelFont)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.leading, 4)
                    .accessibilityLabel("Applying fan mode")
            }
            Spacer(minLength: 3)
            Pill(text: pill, tint: pillTint)
        }
        .frame(height: 19)
    }
}

/// Large number with a quieter unit on the same baseline.
struct MetricValue: View {
    let number: String
    let unit: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(number)
                .font(Theme.valueFont)
                .monospacedDigit()
                .foregroundStyle(Theme.textPrimary)
            Text(unit)
                .font(Theme.labelFont)
                .foregroundStyle(Theme.textSecondary)
        }
        .lineLimit(1)
    }
}

/// Read-only telemetry card: header, value, chart band and caption.
struct MetricCard<Chart: View>: View {
    let header: CardHeader
    let value: MetricValue
    let caption: String
    @ViewBuilder let chart: Chart

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            value.padding(.top, 3)
            chart
                .frame(maxWidth: .infinity)
                .frame(height: Theme.chartHeight)
                .padding(.top, 3)
            Spacer(minLength: 10)
            Text(caption)
                .font(Theme.captionFont)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(header.title)
        .accessibilityValue("\(value.number) \(value.unit), \(header.pill), \(caption)")
    }
}

/// Borderless icon with a hover highlight, used as a menu label.
struct IconLabel: View {
    let systemName: String
    var size: CGFloat = 11
    @State private var isHovered = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(isHovered ? Theme.textPrimary : Theme.textSecondary)
            .frame(width: 22, height: 20)
            .background(isHovered ? Theme.pillFill : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}
