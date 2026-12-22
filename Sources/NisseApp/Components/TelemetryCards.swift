import NisseCore
import SwiftUI

struct CPUCard: View {
    let cpu: CPUMetrics

    var body: some View {
        MetricCard(
            header: CardHeader(
                icon: "cpu",
                tint: Theme.green,
                title: "CPU",
                pill: Format.temperature(cpu.temperatureCelsius)
            ),
            value: MetricValue(number: Format.integer(cpu.totalUsagePercent), unit: "%"),
            caption: caption
        ) {
            CoreBars(loads: cpu.perCoreUsage)
        }
    }

    private var caption: String {
        let status = cpu.status.displayLabel.lowercased()
        return cpu.coreCount > 0 ? "\(status) · \(cpu.coreCount) cores" : status
    }
}

struct GPUCard: View {
    let gpu: GPUMetrics

    var body: some View {
        MetricCard(
            header: CardHeader(
                icon: "square.grid.2x2",
                tint: Theme.amber,
                title: "GPU",
                pill: Format.temperature(gpu.temperatureCelsius)
            ),
            value: MetricValue(number: Format.integer(gpu.utilizationPercent), unit: "%"),
            caption: caption
        ) {
            Sparkline(values: gpu.history, ceiling: 100, color: Theme.amber)
        }
    }

    private var caption: String {
        let status = gpu.status.displayLabel.lowercased()
        if let watts = gpu.powerWatts {
            return "\(status) · \(Format.decimal(watts, maxFraction: 1))W"
        }
        if let cores = gpu.coreCount {
            return "\(status) · \(cores) cores"
        }
        return status
    }
}

struct MemoryCard: View {
    let memory: MemoryMetrics

    var body: some View {
        MetricCard(
            header: CardHeader(
                icon: "memorychip",
                tint: Theme.cream,
                title: "MEM",
                pill: memory.pressure.displayLabel,
                pillTint: pressureTint
            ),
            value: MetricValue(number: Format.integer(memory.usagePercent), unit: "%"),
            caption: caption
        ) {
            CapacityBar(percent: memory.usagePercent, colors: barColors, glow: barColors.last)
        }
    }

    private var pressureTint: Color? {
        switch memory.pressure {
        case .normal: nil
        case .warning: Theme.amber
        case .critical: Theme.coral
        }
    }

    private var barColors: [Color] {
        switch memory.pressure {
        case .normal: [Theme.amber, Theme.cream]
        case .warning: [Theme.cream, Theme.coral]
        case .critical: [Theme.coral, Color(red: 0.93, green: 0.27, blue: 0.27)]
        }
    }

    private var caption: String {
        guard memory.totalBytes > 0 else { return "—" }
        let used = Format.bytes(memory.usedBytes, base: .binary).text
        let total = Format.bytes(memory.totalBytes, base: .binary).text
        return "\(used) / \(total)"
    }
}

struct DiskCard: View {
    let disk: DiskMetrics

    var body: some View {
        let free = Format.bytes(disk.freeBytes, base: .decimal)
        MetricCard(
            header: CardHeader(
                icon: "internaldrive",
                tint: Theme.cyan,
                title: "Free space",
                pill: disk.totalBytes > 0 ? Format.bytes(disk.totalBytes, base: .decimal).text : "—"
            ),
            value: MetricValue(number: free.number, unit: free.unit),
            caption: caption
        ) {
            CapacityBar(percent: disk.usedPercent, colors: [Theme.blue.opacity(0.7), Theme.blue])
        }
    }

    private var caption: String {
        // Writes too small to show as 1 KB/s are treated as no writes.
        guard disk.writeBytesPerSec >= 1000 else {
            return "Read \(Format.rate(disk.readBytesPerSec).text)"
        }
        let read = Format.rate(disk.readBytesPerSec)
        let write = Format.rate(disk.writeBytesPerSec)
        // Share the unit when both sides use the same one.
        return read.unit == write.unit
            ? "R \(read.number) · W \(write.text)"
            : "R \(read.text) · W \(write.text)"
    }
}

struct NetworkCard: View {
    let network: NetworkMetrics

    /// Keeps idle background chatter from filling the chart.
    private static let minimumCeiling: Double = 50_000

    var body: some View {
        let download = Format.rate(network.downloadBytesPerSec)
        let peak = max(network.downloadHistory.max() ?? 0, network.uploadHistory.max() ?? 0)
        let ceiling = max(peak, Self.minimumCeiling)

        MetricCard(
            header: CardHeader(
                icon: "network",
                tint: Theme.cyan,
                title: "Network",
                pill: network.displayName
            ),
            value: MetricValue(number: download.number, unit: download.unit),
            caption: "Upload \(Format.rate(network.uploadBytesPerSec).text)"
        ) {
            ZStack {
                Sparkline(values: network.uploadHistory, ceiling: ceiling, color: Theme.mint, isFilled: false)
                Sparkline(values: network.downloadHistory, ceiling: ceiling, color: Theme.cyan)
            }
        }
    }
}
