import Darwin
import Foundation

/// Lightweight CPU reading used for menu bar polling.
public struct CPUMenuBarSample: Sendable, Equatable {
    public let totalUsagePercent: Double
    public let temperatureCelsius: Double?

    public init(totalUsagePercent: Double, temperatureCelsius: Double?) {
        self.totalUsagePercent = totalUsagePercent
        self.temperatureCelsius = temperatureCelsius
    }
}

/// Samples macOS per-core and aggregate CPU utilization via Mach `host_processor_info`
/// and combines thermal readings from AppleSMC and IOHID.
public final class CPUProvider: @unchecked Sendable {
    private struct CoreTicks {
        var user: UInt32
        var system: UInt32
        var idle: UInt32
        var nice: UInt32
    }

    private let lock = NSLock()
    private let hostPort: mach_port_t
    private let smcClient: SMCClient
    private let hidTempReader: HIDTempReader
    private var previousTicks: [CoreTicks] = []

    public init(smcClient: SMCClient = SMCClient(), hidTempReader: HIDTempReader = HIDTempReader()) {
        self.hostPort = mach_host_self()
        self.smcClient = smcClient
        self.hidTempReader = hidTempReader
    }

    deinit {
        if hostPort != MACH_PORT_NULL {
            mach_port_deallocate(mach_task_self_, hostPort)
        }
    }

    /// Lightweight sampling path for menu bar updates (total CPU % + CPU temp without per-core array allocation).
    public func sampleMenuBar() -> CPUMenuBarSample {
        let totalPercent = readTotalUsageOnly()
        let temp = readCPUTemperature()
        return CPUMenuBarSample(totalUsagePercent: totalPercent, temperatureCelsius: temp)
    }

    /// Full CPU telemetry sampling including per-core utilization and temperature.
    public func sample(cachedHIDTemp: Double? = nil) -> CPUMetrics {
        let temp = readCPUTemperature(cachedHIDTemp: cachedHIDTemp)
        return sample(resolvedTemperature: temp)
    }

    /// Full CPU telemetry sampling using a pre-resolved temperature value to avoid duplicate SMC/HID reads.
    func sample(resolvedTemperature: Double?) -> CPUMetrics {
        let (totalPercent, perCore) = readCoreUsages()
        let coreCount = perCore.isEmpty ? ProcessInfo.processInfo.processorCount : perCore.count

        return CPUMetrics(
            totalUsagePercent: totalPercent,
            perCoreUsage: perCore,
            temperatureCelsius: resolvedTemperature,
            coreCount: coreCount,
            status: LoadStatus.from(usagePercent: totalPercent)
        )
    }

    private func readCPUTemperature(cachedHIDTemp: Double? = nil) -> Double? {
        if let smcTemp = smcClient.readCPUTemperature() {
            return smcTemp
        }
        if let cachedHIDTemp {
            return cachedHIDTemp
        }
        return hidTempReader.readTemperatures().cpuCelsius
    }

    private func readTotalUsageOnly() -> Double {
        var numCPUs: natural_t = 0
        var cpuInfoPtr: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            hostPort,
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfoPtr,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let cpuInfo = cpuInfoPtr else {
            return 0.0
        }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), size)
        }

        let coreCount = Int(numCPUs)
        let stride = Int(CPU_STATE_MAX)

        lock.lock()
        defer { lock.unlock() }

        let hasPrevious = previousTicks.count == coreCount
        if !hasPrevious {
            previousTicks = Array(
                repeating: CoreTicks(user: 0, system: 0, idle: 0, nice: 0),
                count: coreCount
            )
        }

        var totalActive: UInt64 = 0
        var totalAll: UInt64 = 0

        for core in 0..<coreCount {
            let base = core * stride
            let user = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)])
            let idle = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)])
            let nice = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)])

            let current = CoreTicks(user: user, system: system, idle: idle, nice: nice)

            if hasPrevious {
                let prev = previousTicks[core]
                let dUser = UInt64(user &- prev.user)
                let dSystem = UInt64(system &- prev.system)
                let dIdle = UInt64(idle &- prev.idle)
                let dNice = UInt64(nice &- prev.nice)

                let active = dUser + dSystem + dNice
                totalActive += active
                totalAll += active + dIdle
            } else {
                let active = UInt64(user) + UInt64(system) + UInt64(nice)
                totalActive += active
                totalAll += active + UInt64(idle)
            }

            previousTicks[core] = current
        }

        guard totalAll > 0 else { return 0.0 }
        return Self.clampPercent((Double(totalActive) / Double(totalAll)) * 100.0)
    }

    private func readCoreUsages() -> (total: Double, perCore: [Double]) {
        var numCPUs: natural_t = 0
        var cpuInfoPtr: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            hostPort,
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfoPtr,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let cpuInfo = cpuInfoPtr else {
            return (0.0, [])
        }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), size)
        }

        let coreCount = Int(numCPUs)
        let stride = Int(CPU_STATE_MAX)

        lock.lock()
        defer { lock.unlock() }

        let hasPrevious = previousTicks.count == coreCount
        if !hasPrevious {
            previousTicks = Array(
                repeating: CoreTicks(user: 0, system: 0, idle: 0, nice: 0),
                count: coreCount
            )
        }

        var perCore: [Double] = []
        perCore.reserveCapacity(coreCount)

        var totalActive: UInt64 = 0
        var totalAll: UInt64 = 0

        for core in 0..<coreCount {
            let base = core * stride
            let user = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)])
            let idle = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)])
            let nice = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)])

            let current = CoreTicks(user: user, system: system, idle: idle, nice: nice)

            let active: UInt64
            let all: UInt64
            if hasPrevious {
                let prev = previousTicks[core]
                let dUser = UInt64(user &- prev.user)
                let dSystem = UInt64(system &- prev.system)
                let dIdle = UInt64(idle &- prev.idle)
                let dNice = UInt64(nice &- prev.nice)

                active = dUser + dSystem + dNice
                all = active + dIdle
            } else {
                active = UInt64(user) + UInt64(system) + UInt64(nice)
                all = active + UInt64(idle)
            }

            previousTicks[core] = current
            totalActive += active
            totalAll += all

            let corePercent = all > 0 ? Self.clampPercent((Double(active) / Double(all)) * 100.0) : 0.0
            perCore.append(corePercent)
        }

        let totalPercent = totalAll > 0 ? Self.clampPercent((Double(totalActive) / Double(totalAll)) * 100.0) : 0.0
        return (totalPercent, perCore)
    }

    private static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(100.0, max(0.0, value))
    }
}
