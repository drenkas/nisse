import AppKit
import NisseCore

/// Menu bar values rounded to what is actually displayed.
struct StatusReading: Equatable, Sendable {
    let cpu: String
    let temperature: String
    let memory: String

    init(_ snapshot: MenuBarSnapshot) {
        cpu = Format.percent(snapshot.cpuUsagePercent)
        temperature = snapshot.cpuTempCelsius.map { "\(Format.integer($0))°" } ?? "—"
        memory = Format.percent(snapshot.memoryUsagePercent)
    }

    var accessibilityLabel: String {
        let spokenTemperature = temperature == "—" ? "unavailable" : "\(temperature)C"
        return "Nisse. CPU \(cpu), CPU temperature \(spokenTemperature), RAM \(memory)"
    }
}

/// Draws the stacked label/value columns as a template image. AppKit then tints
/// it for light, dark and highlighted menu bars without any redraw on our side.
enum StatusItemRenderer {
    private static let height: CGFloat = 22
    private static let columnSpacing: CGFloat = 8

    static func image(for reading: StatusReading) -> NSImage {
        let columns = [
            Column(label: "CPU", value: reading.cpu, widthTemplate: "100%"),
            Column(label: "TEMP", value: reading.temperature, widthTemplate: "100°"),
            Column(label: "RAM", value: reading.memory, widthTemplate: "100%")
        ]
        let width = columns.map(\.width).reduce(0, +) + columnSpacing * CGFloat(columns.count - 1)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for column in columns {
                column.draw(atX: x)
                x += column.width + columnSpacing
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private struct Column: Sendable {
        let label: String
        let value: String
        let width: CGFloat

        /// `widthTemplate` reserves room for three digits so the item does not jitter.
        init(label: String, value: String, widthTemplate: String) {
            self.label = label
            self.value = value
            let widths = [
                Self.text(label, isLabel: true).size().width,
                Self.text(value, isLabel: false).size().width,
                Self.text(widthTemplate, isLabel: false).size().width
            ]
            width = ceil(widths.max() ?? 0)
        }

        func draw(atX x: CGFloat) {
            Self.text(label, isLabel: true).draw(at: NSPoint(x: x, y: 12))
            Self.text(value, isLabel: false).draw(at: NSPoint(x: x, y: -0.5))
        }

        private static func text(_ string: String, isLabel: Bool) -> NSAttributedString {
            let font: NSFont = isLabel
                ? .systemFont(ofSize: 7.5, weight: .semibold)
                : .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            return NSAttributedString(string: string, attributes: [
                .font: font,
                .foregroundColor: NSColor.black
            ])
        }
    }
}
