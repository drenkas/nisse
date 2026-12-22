import Foundation
import IOKit

/// Errors returned by `SMCClient` during AppleSMC communication.
public enum SMCError: Error, LocalizedError, Sendable, Equatable {
    case serviceNotFound
    case openFailed(Int32)
    case callFailed(Int32)
    case smcResultError(UInt8)
    case invalidKey(String)
    case unsupportedDataType(String)
    case noFansAvailable
    case keyNotReadable(String)

    public var errorDescription: String? {
        switch self {
        case .serviceNotFound:
            return "AppleSMC IOKit service was not found."
        case .openFailed(let code):
            return "Failed to open AppleSMC connection (kern_return_t: \(code))."
        case .callFailed(let code):
            return "AppleSMC struct call failed (kern_return_t: \(code))."
        case .smcResultError(let code):
            return String(format: "AppleSMC returned error code 0x%02X.", code)
        case .invalidKey(let key):
            return "Invalid SMC key '\(key)'."
        case .unsupportedDataType(let type):
            return "Unsupported SMC data type '\(type)'."
        case .noFansAvailable:
            return "No controllable fans were detected on this Mac."
        case .keyNotReadable(let key):
            return "SMC key '\(key)' could not be read."
        }
    }
}

/// Snapshot of a single fan read from AppleSMC.
public struct SMCSingleFanReading: Sendable, Equatable {
    public let index: Int
    public let actualRPM: Int
    public let minRPM: Int
    public let maxRPM: Int
    public let modeRaw: Int

    public init(index: Int, actualRPM: Int, minRPM: Int, maxRPM: Int, modeRaw: Int) {
        self.index = index
        self.actualRPM = actualRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.modeRaw = modeRaw
    }
}

/// Aggregated fan snapshot read from AppleSMC.
public struct SMCFanInfo: Sendable, Equatable {
    public let fanCount: Int
    public let fans: [SMCSingleFanReading]

    public init(fanCount: Int, fans: [SMCSingleFanReading]) {
        self.fanCount = fanCount
        self.fans = fans
    }
}

// MARK: - AppleSMC C ABI Structures

struct SMCKeyDataVers {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

struct SMCKeyDataPLimitData {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

struct SMCKeyDataKeyInfo {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    // Explicit tail padding to match C struct alignment (12 bytes) and prevent Swift from packing following fields.
    var _pad0: UInt8 = 0
    var _pad1: UInt8 = 0
    var _pad2: UInt8 = 0
}

typealias SMCBytes32 = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

struct SMCKeyData {
    var key: UInt32 = 0
    var vers: SMCKeyDataVers = SMCKeyDataVers()
    var _versPad: UInt16 = 0
    var pLimitData: SMCKeyDataPLimitData = SMCKeyDataPLimitData()
    var keyInfo: SMCKeyDataKeyInfo = SMCKeyDataKeyInfo()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var _data8Pad: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes32 = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )
}

/// Native IOKit client for reading and writing AppleSMC keys on Apple Silicon and Intel Macs.
public final class SMCClient: @unchecked Sendable {
    private static let handleYPCEventSelector: UInt32 = 2
    private static let cmdReadKey: UInt8 = 5
    private static let cmdWriteKey: UInt8 = 6
    private static let cmdGetKeyInfo: UInt8 = 9

    /// Candidate CPU temperature SMC keys across M1/M2/M3/M4 and Intel Macs.
    public static let cpuTemperatureKeys: [String] = [
        "Tp09", "Tp01", "Tp05", "Tp0T", "Tp0D", "Tp0H", "Tp0L", "Tp0P",
        "Tp0X", "Tp0b", "Tc0a", "Tc0b", "Tp02", "Tp06", "Tp0A", "Tp0E",
        "TC0P", "TC0D"
    ]

    /// Candidate GPU temperature SMC keys across M1/M2/M3/M4 and Intel Macs.
    public static let gpuTemperatureKeys: [String] = [
        "Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg0f", "Tg0j", "Tg01", "Tg04",
        "TG0P", "TG0D"
    ]

    /// Candidate GPU/SoC power SMC keys.
    public static let gpuPowerKeys: [String] = [
        "PGTR", "PMVR"
    ]

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var keyInfoCache: [UInt32: SMCKeyDataKeyInfo] = [:]

    public init() {
        _ = try? openConnectionLocked()
    }

    deinit {
        lock.lock()
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
        lock.unlock()
    }

    /// Indicates whether an active connection to AppleSMC is currently open.
    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connection != 0
    }

    // MARK: - Static Encoding / Decoding Helpers

    /// Packs a 4-character ASCII key or data type into a big-endian `UInt32`.
    public static func encodeFourCC(_ string: String) -> UInt32 {
        let utf8 = Array(string.utf8.prefix(4))
        var bytes: [UInt8] = [0x20, 0x20, 0x20, 0x20]
        for index in 0..<utf8.count {
            bytes[index] = utf8[index]
        }
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    /// Unpacks a big-endian `UInt32` FourCC into a 4-character ASCII string.
    public static func decodeFourCC(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Decodes raw SMC bytes according to the SMC key's FourCC data type.
    public static func decodeValue(bytes: [UInt8], dataSize: Int, dataType: String) -> Double? {
        guard dataSize > 0, bytes.count >= dataSize else { return nil }

        switch dataType {
        case "flt ":
            guard dataSize >= 4 else { return nil }
            // Apple Silicon SMC stores `flt ` as little-endian IEEE 754 float32.
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let value = Float(bitPattern: bits)
            guard value.isFinite else { return nil }
            return Double(value)

        case "sp78":
            guard dataSize >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0

        case "fpe2":
            guard dataSize >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0

        case "ui8 ":
            return Double(bytes[0])

        case "ui16":
            guard dataSize >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw)

        case "ui32":
            guard dataSize >= 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(raw)

        case "si8 ":
            return Double(Int8(bitPattern: bytes[0]))

        case "si16":
            guard dataSize >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw)

        default:
            return nil
        }
    }

    /// Encodes a numeric value into raw SMC bytes for the specified FourCC data type.
    public static func encodeValue(_ value: Double, dataType: String, dataSize: Int) -> [UInt8]? {
        guard value.isFinite, dataSize > 0 else { return nil }

        switch dataType {
        case "flt ":
            guard dataSize >= 4 else { return nil }
            let bits = Float(value).bitPattern
            return [
                UInt8(bits & 0xFF),
                UInt8((bits >> 8) & 0xFF),
                UInt8((bits >> 16) & 0xFF),
                UInt8((bits >> 24) & 0xFF)
            ]

        case "fpe2":
            guard dataSize >= 2 else { return nil }
            let scaled = max(0.0, min(Double(UInt16.max), (value * 4.0).rounded()))
            let raw = UInt16(scaled)
            return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]

        case "sp78":
            guard dataSize >= 2 else { return nil }
            let scaled = max(Double(Int16.min), min(Double(Int16.max), (value * 256.0).rounded()))
            let raw = UInt16(bitPattern: Int16(scaled))
            return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]

        case "ui8 ":
            let clamped = max(0.0, min(255.0, value.rounded()))
            return [UInt8(clamped)]

        case "ui16":
            guard dataSize >= 2 else { return nil }
            let clamped = max(0.0, min(Double(UInt16.max), value.rounded()))
            let raw = UInt16(clamped)
            return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]

        case "ui32":
            guard dataSize >= 4 else { return nil }
            let clamped = max(0.0, min(Double(UInt32.max), value.rounded()))
            let raw = UInt32(clamped)
            return [
                UInt8((raw >> 24) & 0xFF),
                UInt8((raw >> 16) & 0xFF),
                UInt8((raw >> 8) & 0xFF),
                UInt8(raw & 0xFF)
            ]

        default:
            return nil
        }
    }

    // MARK: - Key Read / Write

    /// Reads and decodes a numeric SMC key value, returning `nil` if unavailable.
    public func readKey(_ key: String) -> Double? {
        guard key.utf8.count == 4 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return try? readKeyLocked(key)
    }

    /// Writes a numeric value to an SMC key, encoding it using the key's native SMC type.
    public func writeKey(_ key: String, value: Double) throws {
        guard key.utf8.count == 4 else {
            throw SMCError.invalidKey(key)
        }
        lock.lock()
        defer { lock.unlock() }
        try writeKeyLocked(key, value: value)
    }

    // MARK: - High-Level Telemetry & Fan APIs

    /// Reads the average valid CPU temperature in Celsius from AppleSMC keys.
    public func readCPUTemperature() -> Double? {
        readAverageTemperature(keys: Self.cpuTemperatureKeys)
    }

    /// Reads the average valid GPU temperature in Celsius from AppleSMC keys.
    public func readGPUTemperature() -> Double? {
        readAverageTemperature(keys: Self.gpuTemperatureKeys)
    }

    /// Reads GPU power in watts if available on this Mac.
    public func readGPUPowerWatts() -> Double? {
        for key in Self.gpuPowerKeys {
            if let value = readKey(key), value >= 0.0, value <= 250.0 {
                return value
            }
        }
        return nil
    }

    /// Reads fan count and per-fan RPM/mode telemetry from AppleSMC.
    public func readFanInfo() -> SMCFanInfo {
        guard let rawCount = readKey("FNum") else {
            return SMCFanInfo(fanCount: 0, fans: [])
        }
        let count = Self.clampedInt(rawCount, min: 0, max: 8)
        guard count > 0 else {
            return SMCFanInfo(fanCount: 0, fans: [])
        }

        var readings: [SMCSingleFanReading] = []
        readings.reserveCapacity(count)

        for index in 0..<count {
            let actual = Self.clampedInt(readKey("F\(index)Ac"), min: 0, max: 100_000)
            let minRPM = Self.clampedInt(readKey("F\(index)Mn"), min: 0, max: 100_000)
            let maxRPM = Self.clampedInt(readKey("F\(index)Mx"), min: 0, max: 100_000)
            let modeRaw = Self.clampedInt(readKey("F\(index)Md"), min: 0, max: 255)
            readings.append(
                SMCSingleFanReading(
                    index: index,
                    actualRPM: actual,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    modeRaw: modeRaw
                )
            )
        }

        return SMCFanInfo(fanCount: count, fans: readings)
    }

    /// Applies the requested fan mode to all detected fans. Requires root privileges on macOS.
    public func setFanMode(_ mode: FanMode) throws {
        lock.lock()
        defer { lock.unlock() }

        try ensureConnectionLocked()

        let rawCount = try? readKeyLocked("FNum")
        let fanCount = Self.clampedInt(rawCount, min: 0, max: 8)
        guard fanCount > 0 else {
            throw SMCError.noFansAvailable
        }

        switch mode {
        case .auto:
            // Restore all fans to automatic control before clearing the thermalmonitord unlock key.
            var lastError: Error?
            for index in 0..<fanCount {
                do {
                    try writeKeyLocked("F\(index)Md", value: 0)
                } catch {
                    lastError = error
                }
            }
            _ = try? writeKeyLocked("Ftst", value: 0)
            if let lastError {
                throw lastError
            }

        case .cool, .max:
            // Attempt manual mode on fan 0 first; if blocked (e.g. M3/M4 0x82), unlock via Ftst = 1.
            var unlockedWithFtst = false
            do {
                try writeKeyLocked("F0Md", value: 1)
            } catch {
                try? writeKeyLocked("Ftst", value: 1)
                unlockedWithFtst = true
                // Brief pause to allow thermalmonitord/SMC to observe the unlock flag.
                Thread.sleep(forTimeInterval: 0.05)
                try writeKeyLocked("F0Md", value: 1)
            }

            for index in 0..<fanCount {
                if index > 0 {
                    do {
                        try writeKeyLocked("F\(index)Md", value: 1)
                    } catch {
                        if !unlockedWithFtst {
                            try? writeKeyLocked("Ftst", value: 1)
                            unlockedWithFtst = true
                            Thread.sleep(forTimeInterval: 0.05)
                            try writeKeyLocked("F\(index)Md", value: 1)
                        } else {
                            throw error
                        }
                    }
                }

                let rawMin = (try? readKeyLocked("F\(index)Mn")).flatMap { $0.isFinite ? $0 : nil } ?? 1200.0
                let rawMax = (try? readKeyLocked("F\(index)Mx")).flatMap { $0.isFinite ? $0 : nil } ?? 5500.0
                let minRPM = max(0.0, min(100_000.0, rawMin))
                let safeMax = max(minRPM, min(100_000.0, rawMax))
                let targetRPM: Double
                switch mode {
                case .cool:
                    targetRPM = minRPM + 0.70 * (safeMax - minRPM)
                case .max:
                    targetRPM = safeMax
                case .auto:
                    targetRPM = minRPM
                }

                try writeKeyLocked("F\(index)Tg", value: targetRPM)
            }
        }
    }

    // MARK: - Private Locked Helpers

    private func readAverageTemperature(keys: [String]) -> Double? {
        var sum = 0.0
        var count = 0
        for key in keys {
            if let value = readKey(key), value >= 15.0, value <= 125.0 {
                sum += value
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return sum / Double(count)
    }

    private func openConnectionLocked() throws {
        if connection != 0 { return }
        guard let matching = IOServiceMatching("AppleSMC") else {
            throw SMCError.serviceNotFound
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            throw SMCError.serviceNotFound
        }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard result == kIOReturnSuccess else {
            throw SMCError.openFailed(result)
        }
        connection = conn
    }

    private func ensureConnectionLocked() throws {
        if connection != 0 { return }
        try openConnectionLocked()
    }

    private func callSMCLocked(input: SMCKeyData) throws -> SMCKeyData {
        try ensureConnectionLocked()

        var inputStruct = input
        var outputStruct = SMCKeyData()
        let inputSize = MemoryLayout<SMCKeyData>.stride
        var outputSize = MemoryLayout<SMCKeyData>.stride

        let kr = IOConnectCallStructMethod(
            connection,
            Self.handleYPCEventSelector,
            &inputStruct,
            inputSize,
            &outputStruct,
            &outputSize
        )
        guard kr == kIOReturnSuccess else {
            throw SMCError.callFailed(kr)
        }
        if outputStruct.result != 0 {
            throw SMCError.smcResultError(outputStruct.result)
        }
        return outputStruct
    }

    private func getKeyInfoLocked(keyCode: UInt32) throws -> SMCKeyDataKeyInfo {
        if let cached = keyInfoCache[keyCode] {
            return cached
        }
        var input = SMCKeyData()
        input.key = keyCode
        input.data8 = Self.cmdGetKeyInfo
        let output = try callSMCLocked(input: input)
        keyInfoCache[keyCode] = output.keyInfo
        return output.keyInfo
    }

    private func readKeyLocked(_ key: String) throws -> Double {
        let keyCode = Self.encodeFourCC(key)
        let info = try getKeyInfoLocked(keyCode: keyCode)

        var input = SMCKeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdReadKey

        let output = try callSMCLocked(input: input)
        let rawBytes = Self.extractBytes(output.bytes, count: Int(info.dataSize))
        let dataType = Self.decodeFourCC(info.dataType)

        guard let value = Self.decodeValue(bytes: rawBytes, dataSize: Int(info.dataSize), dataType: dataType) else {
            throw SMCError.unsupportedDataType(dataType)
        }
        return value
    }

    private func writeKeyLocked(_ key: String, value: Double) throws {
        let keyCode = Self.encodeFourCC(key)
        let info = try getKeyInfoLocked(keyCode: keyCode)
        let dataType = Self.decodeFourCC(info.dataType)

        guard info.dataSize > 0, info.dataSize <= 32 else {
            throw SMCError.unsupportedDataType(dataType)
        }

        guard let encoded = Self.encodeValue(value, dataType: dataType, dataSize: Int(info.dataSize)) else {
            throw SMCError.unsupportedDataType(dataType)
        }

        var input = SMCKeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdWriteKey
        Self.writeBytes(encoded, into: &input.bytes)

        _ = try callSMCLocked(input: input)
    }

    static func clampedInt(_ value: Double?, min minValue: Int, max maxValue: Int) -> Int {
        guard let value, value.isFinite else { return minValue }
        let rounded = value.rounded()
        if rounded <= Double(minValue) { return minValue }
        if rounded >= Double(maxValue) { return maxValue }
        return Int(rounded)
    }

    private static func extractBytes(_ tuple: SMCBytes32, count: Int) -> [UInt8] {
        let safeCount = max(0, min(32, count))
        var copy = tuple
        return withUnsafeBytes(of: &copy) { buffer in
            Array(buffer.prefix(safeCount))
        }
    }

    private static func writeBytes(_ source: [UInt8], into tuple: inout SMCBytes32) {
        let safeCount = min(32, source.count)
        withUnsafeMutableBytes(of: &tuple) { buffer in
            for index in 0..<safeCount {
                buffer[index] = source[index]
            }
        }
    }
}
