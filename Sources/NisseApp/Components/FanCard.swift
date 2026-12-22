import NisseCore
import SwiftUI

/// Fan speed and the three control presets.
struct FanCard: View {
    let fan: FanMetrics
    let onSelect: (FanMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                CardHeader(
                    icon: "fan",
                    tint: Theme.silver,
                    title: "Fan",
                    pill: speedLabel,
                    isBusy: fan.isApplyingMode
                )
                MetricValue(number: rpm, unit: "RPM")
                    .padding(.top, 3)
                Text(fan.lastError ?? fan.statusDescription)
                    .font(Theme.captionFont)
                    .foregroundStyle(fan.lastError == nil ? Theme.textSecondary : Theme.coral)
                    .lineLimit(fan.lastError == nil ? 1 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(fan.lastError ?? fan.statusDescription)
                    .padding(.top, 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Fan")
            .accessibilityValue("\(rpm) RPM, \(speedLabel), \(fan.lastError ?? fan.statusDescription)")

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                ForEach(FanMode.allCases) { mode in
                    let isActive = fan.isAvailable && fan.mode == mode
                    Button(mode.displayLabel) { onSelect(mode) }
                        .buttonStyle(FanModeButtonStyle(isActive: isActive))
                        .accessibilityLabel("\(mode.displayLabel) fan mode")
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                }
            }
            .disabled(!fan.isAvailable || fan.isApplyingMode)
        }
        .cardSurface()
        .accessibilityElement(children: .contain)
    }

    private var rpm: String {
        fan.isAvailable ? Format.integer(Double(fan.currentRPM)) : "—"
    }

    private var speedLabel: String {
        fan.isAvailable && fan.currentRPM > 0 ? "Speed \(Format.percent(fan.speedPercent))" : "Off"
    }
}

/// Capsule segment with a warm highlight for the active preset.
private struct FanModeButtonStyle: ButtonStyle {
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        Segment(configuration: configuration, isActive: isActive)
    }

    private struct Segment: View {
        let configuration: Configuration
        let isActive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background(fill, in: Capsule())
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.5)
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            if isActive { return Theme.amber.opacity(configuration.isPressed ? 0.4 : 0.3) }
            if configuration.isPressed { return .white.opacity(0.18) }
            return .white.opacity(isHovered && isEnabled ? 0.13 : 0.07)
        }
    }
}
