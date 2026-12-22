import Darwin
import Foundation

/// Samples macOS memory breakdown and memory pressure using Mach VM statistics and sysctl.
public final class MemoryProvider: Sendable {
    private let hostPort: mach_port_t
    private let pageSize64: UInt64

    public init() {
        let port = mach_host_self()
        self.hostPort = port
        var pageSize: vm_size_t = 0
        host_page_size(port, &pageSize)
        self.pageSize64 = UInt64(pageSize > 0 ? pageSize : 4096)
    }

    deinit {
        if hostPort != MACH_PORT_NULL {
            mach_port_deallocate(mach_task_self_, hostPort)
        }
    }

    /// Samples detailed memory metrics following Activity Monitor's accounting formula.
    public func sample() -> MemoryMetrics {
        let totalBytes = ProcessInfo.processInfo.physicalMemory

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )

        let kr = withUnsafeMutablePointer(to: &vmStats) { statsPtr -> kern_return_t in
            statsPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            return MemoryMetrics(
                usagePercent: 0,
                usedBytes: 0,
                totalBytes: totalBytes,
                appBytes: 0,
                wiredBytes: 0,
                compressedBytes: 0,
                pressure: .normal
            )
        }

        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0

        let appBytes = appPages * pageSize64
        let wiredBytes = UInt64(vmStats.wire_count) * pageSize64
        let compressedBytes = UInt64(vmStats.compressor_page_count) * pageSize64
        let usedBytes = min(totalBytes, appBytes + wiredBytes + compressedBytes)

        let usagePercent: Double
        if totalBytes > 0 {
            usagePercent = min(100.0, max(0.0, (Double(usedBytes) / Double(totalBytes)) * 100.0))
        } else {
            usagePercent = 0.0
        }

        let pressure = readMemoryPressure(fallbackUsagePercent: usagePercent)

        return MemoryMetrics(
            usagePercent: usagePercent,
            usedBytes: usedBytes,
            totalBytes: totalBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            pressure: pressure
        )
    }

    private func readMemoryPressure(fallbackUsagePercent: Double) -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        if result == 0 {
            switch level {
            case 1:
                return .normal
            case 2:
                return .warning
            case 4:
                return .critical
            default:
                break
            }
        }

        switch fallbackUsagePercent {
        case ..<75.0:
            return .normal
        case 75.0..<90.0:
            return .warning
        default:
            return .critical
        }
    }
}
