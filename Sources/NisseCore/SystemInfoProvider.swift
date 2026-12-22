import Darwin
import Foundation

/// Provides hardware, OS version, and formatted uptime metadata for the popover header.
public final class SystemInfoProvider: Sendable {
    private let cachedChipName: String

    public init() {
        self.cachedChipName = Self.readChipName()
    }

    /// Collects current system info, optionally incorporating GPU core count from `GPUProvider`.
    public func sample(gpuCoreCount: Int?) -> SystemInfo {
        let totalMemoryGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
        let osVersion = readOSVersion()
        let uptimeFormatted = Self.formatUptime(seconds: readUptimeSeconds())
        let cpuCoreCount = ProcessInfo.processInfo.processorCount

        return SystemInfo(
            chipName: cachedChipName,
            totalMemoryGB: totalMemoryGB,
            osVersion: osVersion,
            uptimeFormatted: uptimeFormatted,
            cpuCoreCount: cpuCoreCount,
            gpuCoreCount: gpuCoreCount
        )
    }

    /// Formats elapsed uptime seconds into a concise human-readable label (e.g. "up 1 day, 21 hrs").
    public static func formatUptime(seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds))
        let days = totalSeconds / 86_400
        let hours = (totalSeconds % 86_400) / 3_600
        let mins = (totalSeconds % 3_600) / 60

        if days > 0 {
            let dayUnit = days == 1 ? "day" : "days"
            let hrUnit = hours == 1 ? "hr" : "hrs"
            return "up \(days) \(dayUnit), \(hours) \(hrUnit)"
        }
        if hours > 0 {
            let hrUnit = hours == 1 ? "hr" : "hrs"
            let minUnit = mins == 1 ? "min" : "mins"
            return "up \(hours) \(hrUnit), \(mins) \(minUnit)"
        }
        let minUnit = mins == 1 ? "min" : "mins"
        return "up \(mins) \(minUnit)"
    }

    private static func readChipName() -> String {
        var size: size_t = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return "Apple Silicon"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else {
            return "Apple Silicon"
        }
        let raw = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !raw.isEmpty else { return "Apple Silicon" }
        if raw.hasPrefix("Apple ") {
            return String(raw.dropFirst("Apple ".count))
        }
        return raw
    }

    private func readOSVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if v.patchVersion > 0 {
            return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        }
        return "macOS \(v.majorVersion).\(v.minorVersion)"
    }

    private func readUptimeSeconds() -> TimeInterval {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]

        let result = sysctl(&mib, UInt32(mib.count), &bootTime, &size, nil, 0)
        guard result == 0, bootTime.tv_sec > 0 else {
            return ProcessInfo.processInfo.systemUptime
        }

        let now = Date().timeIntervalSince1970
        let boot = TimeInterval(bootTime.tv_sec) + (TimeInterval(bootTime.tv_usec) / 1_000_000.0)
        return max(0, now - boot)
    }
}
