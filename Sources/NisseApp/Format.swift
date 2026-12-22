import Foundation

/// Compact, locale-aware number formatting shared by the menu bar and popover.
enum Format {
    /// A number and its unit, kept apart so they can be styled differently.
    struct Quantity: Equatable {
        let number: String
        let unit: String

        var text: String { "\(number) \(unit)" }
    }

    enum ByteBase: Double {
        /// Storage and network throughput, as shown by Finder and Activity Monitor.
        case decimal = 1000
        /// Physical memory.
        case binary = 1024
    }

    static func integer(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return value.formatted(.number.precision(.fractionLength(0)))
    }

    static func percent(_ value: Double) -> String {
        "\(integer(min(max(value, 0), 100)))%"
    }

    static func temperature(_ celsius: Double?) -> String {
        celsius.map { "\(integer($0))°C" } ?? "—"
    }

    static func decimal(_ value: Double, maxFraction: Int) -> String {
        guard value.isFinite else { return "0" }
        return value.formatted(.number.precision(.fractionLength(0...maxFraction)))
    }

    /// Process CPU load; may exceed 100 for multi-threaded processes.
    static func processCPU(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return value.formatted(.number.precision(.fractionLength(1)))
    }

    /// Scales bytes to the largest fitting unit, starting at KB.
    static func bytes(_ bytes: Double, base: ByteBase) -> Quantity {
        let units = ["KB", "MB", "GB", "TB"]
        var value = max(bytes.isFinite ? bytes : 0, 0) / base.rawValue
        var index = 0
        // 999.5 would round up to a four-digit value, so step to the next unit early.
        while value >= 999.5, index < units.count - 1 {
            value /= base.rawValue
            index += 1
        }
        let fraction: Int
        switch index {
        case 0: fraction = 0
        case 1: fraction = value < 100 ? 1 : 0
        default: fraction = value < 100 ? 2 : 0
        }
        return Quantity(number: decimal(value, maxFraction: fraction), unit: units[index])
    }

    static func bytes(_ count: UInt64, base: ByteBase) -> Quantity {
        bytes(Double(count), base: base)
    }

    static func rate(_ bytesPerSecond: Double) -> Quantity {
        let quantity = bytes(bytesPerSecond, base: .decimal)
        return Quantity(number: quantity.number, unit: "\(quantity.unit)/s")
    }
}
