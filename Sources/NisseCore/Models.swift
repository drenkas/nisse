import Foundation

// MARK: - Status Enums

/// Represents the current load level of a compute subsystem such as CPU or GPU.
public enum LoadStatus: String, Sendable, Equatable, CaseIterable {
    case idle
    case normal
    case busy
    case heavy

    /// Human-readable label for UI display.
    public var displayLabel: String {
        switch self {
        case .idle:
            return "Idle"
        case .normal:
            return "Normal"
        case .busy:
            return "Busy"
        case .heavy:
            return "Heavy"
        }
    }

    /// Maps a utilization percentage (0...100) to a qualitative load status.
    public static func from(usagePercent: Double) -> LoadStatus {
        switch usagePercent {
        case ..<15:
            return .idle
        case 15..<50:
            return .normal
        case 50..<80:
            return .busy
        default:
            return .heavy
        }
    }
}

/// Represents macOS memory pressure state.
public enum MemoryPressure: String, Sendable, Equatable, CaseIterable {
    case normal
    case warning
    case critical

    /// Human-readable label for UI display.
    public var displayLabel: String {
        switch self {
        case .normal:
            return "Normal"
        case .warning:
            return "Warning"
        case .critical:
            return "Critical"
        }
    }
}

/// Supported fan control presets for the privileged SMC fan helper.
public enum FanMode: String, Sendable, Equatable, CaseIterable, Identifiable {
    case auto
    case cool
    case max

    public var id: String { rawValue }

    /// Human-readable label for UI display.
    public var displayLabel: String {
        switch self {
        case .auto:
            return "Auto"
        case .cool:
            return "Cool"
        case .max:
            return "Max"
        }
    }

    /// Target fan speed percentage for manual presets, or nil when macOS manages fan speed.
    public var targetSpeedPercent: Double? {
        switch self {
        case .auto:
            return nil
        case .cool:
            return 70.0
        case .max:
            return 100.0
        }
    }
}

/// Sorting criterion for the top processes list.
public enum ProcessSortField: String, Sendable, Equatable, CaseIterable, Identifiable {
    case cpu
    case memory

    public var id: String { rawValue }

    /// Human-readable label for UI display.
    public var displayLabel: String {
        switch self {
        case .cpu:
            return "CPU"
        case .memory:
            return "Memory"
        }
    }
}

// MARK: - Telemetry Models

/// Static and slowly changing hardware and OS metadata.
public struct SystemInfo: Sendable, Equatable {
    public let chipName: String
    public let totalMemoryGB: Int
    public let osVersion: String
    public let uptimeFormatted: String
    public let cpuCoreCount: Int
    public let gpuCoreCount: Int?

    public init(
        chipName: String,
        totalMemoryGB: Int,
        osVersion: String,
        uptimeFormatted: String,
        cpuCoreCount: Int,
        gpuCoreCount: Int?
    ) {
        self.chipName = chipName
        self.totalMemoryGB = totalMemoryGB
        self.osVersion = osVersion
        self.uptimeFormatted = uptimeFormatted
        self.cpuCoreCount = cpuCoreCount
        self.gpuCoreCount = gpuCoreCount
    }
}

/// Lightweight telemetry snapshot displayed in the macOS menu bar.
public struct MenuBarSnapshot: Sendable, Equatable {
    public let cpuUsagePercent: Double
    public let cpuTempCelsius: Double?
    public let memoryUsagePercent: Double

    public init(
        cpuUsagePercent: Double,
        cpuTempCelsius: Double?,
        memoryUsagePercent: Double
    ) {
        self.cpuUsagePercent = cpuUsagePercent
        self.cpuTempCelsius = cpuTempCelsius
        self.memoryUsagePercent = memoryUsagePercent
    }
}

/// Detailed CPU utilization and thermal metrics.
public struct CPUMetrics: Sendable, Equatable {
    public let totalUsagePercent: Double
    /// Per-core utilization values in the 0...100 range.
    public let perCoreUsage: [Double]
    public let temperatureCelsius: Double?
    public let coreCount: Int
    public let status: LoadStatus

    public init(
        totalUsagePercent: Double,
        perCoreUsage: [Double],
        temperatureCelsius: Double?,
        coreCount: Int,
        status: LoadStatus
    ) {
        self.totalUsagePercent = totalUsagePercent
        self.perCoreUsage = perCoreUsage
        self.temperatureCelsius = temperatureCelsius
        self.coreCount = coreCount
        self.status = status
    }
}

/// Detailed GPU utilization, thermal, power, and sparkline history metrics.
public struct GPUMetrics: Sendable, Equatable {
    public let utilizationPercent: Double
    public let temperatureCelsius: Double?
    public let powerWatts: Double?
    public let coreCount: Int?
    public let status: LoadStatus
    /// Recent utilization samples in the 0...100 range for sparkline rendering.
    public let history: [Double]

    public init(
        utilizationPercent: Double,
        temperatureCelsius: Double?,
        powerWatts: Double?,
        coreCount: Int?,
        status: LoadStatus,
        history: [Double]
    ) {
        self.utilizationPercent = utilizationPercent
        self.temperatureCelsius = temperatureCelsius
        self.powerWatts = powerWatts
        self.coreCount = coreCount
        self.status = status
        self.history = history
    }
}

/// Memory usage breakdown and pressure state.
public struct MemoryMetrics: Sendable, Equatable {
    public let usagePercent: Double
    public let usedBytes: UInt64
    public let totalBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let pressure: MemoryPressure

    public init(
        usagePercent: Double,
        usedBytes: UInt64,
        totalBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        pressure: MemoryPressure
    ) {
        self.usagePercent = usagePercent
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.pressure = pressure
    }
}

/// Primary storage capacity and I/O throughput metrics.
public struct DiskMetrics: Sendable, Equatable {
    public let freeBytes: UInt64
    public let totalBytes: UInt64
    public let usedPercent: Double
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double

    public init(
        freeBytes: UInt64,
        totalBytes: UInt64,
        usedPercent: Double,
        readBytesPerSec: Double,
        writeBytesPerSec: Double
    ) {
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.usedPercent = usedPercent
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
    }
}

/// Active network interface throughput and history metrics.
public struct NetworkMetrics: Sendable, Equatable {
    public let interfaceName: String
    public let displayName: String
    public let downloadBytesPerSec: Double
    public let uploadBytesPerSec: Double
    public let downloadHistory: [Double]
    public let uploadHistory: [Double]

    public init(
        interfaceName: String,
        displayName: String,
        downloadBytesPerSec: Double,
        uploadBytesPerSec: Double,
        downloadHistory: [Double],
        uploadHistory: [Double]
    ) {
        self.interfaceName = interfaceName
        self.displayName = displayName
        self.downloadBytesPerSec = downloadBytesPerSec
        self.uploadBytesPerSec = uploadBytesPerSec
        self.downloadHistory = downloadHistory
        self.uploadHistory = uploadHistory
    }
}

/// Fan speed, availability, and control mode state.
public struct FanMetrics: Sendable, Equatable {
    public let isAvailable: Bool
    public let fanCount: Int
    public let currentRPM: Int
    public let minRPM: Int
    public let maxRPM: Int
    public let speedPercent: Double
    public let mode: FanMode
    public let statusDescription: String
    public let isApplyingMode: Bool
    public let lastError: String?

    public init(
        isAvailable: Bool,
        fanCount: Int,
        currentRPM: Int,
        minRPM: Int,
        maxRPM: Int,
        speedPercent: Double,
        mode: FanMode,
        statusDescription: String,
        isApplyingMode: Bool,
        lastError: String?
    ) {
        self.isAvailable = isAvailable
        self.fanCount = fanCount
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.speedPercent = speedPercent
        self.mode = mode
        self.statusDescription = statusDescription
        self.isApplyingMode = isApplyingMode
        self.lastError = lastError
    }
}

/// A single running process or grouped application entry for the top processes table.
public struct ProcessEntry: Sendable, Equatable, Identifiable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let memoryBytes: UInt64
    public let cpuPercent: Double
    public let isOwnUser: Bool
    public let processCount: Int
    public let memberPIDs: [Int32]

    public init(
        pid: Int32,
        name: String,
        memoryBytes: UInt64,
        cpuPercent: Double,
        isOwnUser: Bool,
        processCount: Int = 1,
        memberPIDs: [Int32]? = nil
    ) {
        self.pid = pid
        self.name = name
        self.memoryBytes = memoryBytes
        self.cpuPercent = cpuPercent
        self.isOwnUser = isOwnUser
        self.processCount = max(1, processCount)
        self.memberPIDs = memberPIDs ?? [pid]
    }
}

/// Aggregated telemetry snapshot rendered inside the popover dashboard.
public struct PopoverSnapshot: Sendable, Equatable {
    public let systemInfo: SystemInfo
    public let cpu: CPUMetrics
    public let gpu: GPUMetrics
    public let memory: MemoryMetrics
    public let disk: DiskMetrics
    public let network: NetworkMetrics
    public let fan: FanMetrics
    public let topProcesses: [ProcessEntry]

    public init(
        systemInfo: SystemInfo,
        cpu: CPUMetrics,
        gpu: GPUMetrics,
        memory: MemoryMetrics,
        disk: DiskMetrics,
        network: NetworkMetrics,
        fan: FanMetrics,
        topProcesses: [ProcessEntry]
    ) {
        self.systemInfo = systemInfo
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.disk = disk
        self.network = network
        self.fan = fan
        self.topProcesses = topProcesses
    }
}

// MARK: - Placeholder & Preview Snapshots

public extension MenuBarSnapshot {
    /// Initial zeroed/neutral snapshot before live telemetry arrives.
    static let placeholder = MenuBarSnapshot(
        cpuUsagePercent: 0,
        cpuTempCelsius: nil,
        memoryUsagePercent: 0
    )

    /// Realistic sample snapshot for SwiftUI previews and UI prototyping.
    static let preview = MenuBarSnapshot(
        cpuUsagePercent: 28.4,
        cpuTempCelsius: 52.0,
        memoryUsagePercent: 64.2
    )
}

public extension PopoverSnapshot {
    /// Initial neutral snapshot before live telemetry arrives.
    static let placeholder = PopoverSnapshot(
        systemInfo: SystemInfo(
            chipName: "Apple Silicon",
            totalMemoryGB: 0,
            osVersion: "macOS",
            uptimeFormatted: "—",
            cpuCoreCount: 0,
            gpuCoreCount: nil
        ),
        cpu: CPUMetrics(
            totalUsagePercent: 0,
            perCoreUsage: [],
            temperatureCelsius: nil,
            coreCount: 0,
            status: .idle
        ),
        gpu: GPUMetrics(
            utilizationPercent: 0,
            temperatureCelsius: nil,
            powerWatts: nil,
            coreCount: nil,
            status: .idle,
            history: []
        ),
        memory: MemoryMetrics(
            usagePercent: 0,
            usedBytes: 0,
            totalBytes: 0,
            appBytes: 0,
            wiredBytes: 0,
            compressedBytes: 0,
            pressure: .normal
        ),
        disk: DiskMetrics(
            freeBytes: 0,
            totalBytes: 0,
            usedPercent: 0,
            readBytesPerSec: 0,
            writeBytesPerSec: 0
        ),
        network: NetworkMetrics(
            interfaceName: "en0",
            displayName: "Wi-Fi",
            downloadBytesPerSec: 0,
            uploadBytesPerSec: 0,
            downloadHistory: [],
            uploadHistory: []
        ),
        fan: FanMetrics(
            isAvailable: false,
            fanCount: 0,
            currentRPM: 0,
            minRPM: 0,
            maxRPM: 0,
            speedPercent: 0,
            mode: .auto,
            statusDescription: "Managed by macOS",
            isApplyingMode: false,
            lastError: nil
        ),
        topProcesses: []
    )

    /// Realistic sample snapshot for SwiftUI previews and UI development.
    static let preview = PopoverSnapshot(
        systemInfo: SystemInfo(
            chipName: "Apple M3 Pro",
            totalMemoryGB: 36,
            osVersion: "macOS 15.2",
            uptimeFormatted: "3d 14h 22m",
            cpuCoreCount: 12,
            gpuCoreCount: 18
        ),
        cpu: CPUMetrics(
            totalUsagePercent: 28.4,
            perCoreUsage: [42, 35, 31, 29, 26, 22, 38, 24, 18, 21, 27, 28],
            temperatureCelsius: 52.3,
            coreCount: 12,
            status: .normal
        ),
        gpu: GPUMetrics(
            utilizationPercent: 18.5,
            temperatureCelsius: 48.1,
            powerWatts: 6.4,
            coreCount: 18,
            status: .normal,
            history: [12, 15, 14, 22, 26, 19, 17, 20, 18, 18.5]
        ),
        memory: MemoryMetrics(
            usagePercent: 64.2,
            usedBytes: 24_800_000_000,
            totalBytes: 38_654_705_664,
            appBytes: 15_200_000_000,
            wiredBytes: 5_400_000_000,
            compressedBytes: 4_200_000_000,
            pressure: .normal
        ),
        disk: DiskMetrics(
            freeBytes: 312_000_000_000,
            totalBytes: 1_000_000_000_000,
            usedPercent: 68.8,
            readBytesPerSec: 18_500_000,
            writeBytesPerSec: 6_200_000
        ),
        network: NetworkMetrics(
            interfaceName: "en0",
            displayName: "Wi-Fi",
            downloadBytesPerSec: 4_250_000,
            uploadBytesPerSec: 680_000,
            downloadHistory: [1_200_000, 2_800_000, 3_400_000, 5_100_000, 4_250_000],
            uploadHistory: [240_000, 510_000, 420_000, 790_000, 680_000]
        ),
        fan: FanMetrics(
            isAvailable: true,
            fanCount: 2,
            currentRPM: 1850,
            minRPM: 1200,
            maxRPM: 5800,
            speedPercent: 31.9,
            mode: .auto,
            statusDescription: "Managed by macOS",
            isApplyingMode: false,
            lastError: nil
        ),
        topProcesses: [
            ProcessEntry(pid: 412, name: "WindowServer", memoryBytes: 1_450_000_000, cpuPercent: 12.4, isOwnUser: false),
            ProcessEntry(pid: 1842, name: "swift-frontend", memoryBytes: 2_380_000_000, cpuPercent: 48.2, isOwnUser: true),
            ProcessEntry(pid: 924, name: "Safari", memoryBytes: 1_920_000_000, cpuPercent: 6.1, isOwnUser: true),
            ProcessEntry(pid: 1105, name: "Ghostty", memoryBytes: 420_000_000, cpuPercent: 3.4, isOwnUser: true),
            ProcessEntry(pid: 678, name: "Music", memoryBytes: 310_000_000, cpuPercent: 1.8, isOwnUser: true)
        ]
    )
}
