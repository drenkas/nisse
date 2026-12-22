import Foundation
import IOKit

/// Samples root volume capacity and aggregate block storage read/write throughput via IOKit.
public final class DiskProvider: @unchecked Sendable {
    private struct IOBaseline {
        let bytesRead: UInt64
        let bytesWritten: UInt64
        let timestamp: TimeInterval
    }

    private let lock = NSLock()
    private var previousBaseline: IOBaseline?

    public init() {}

    /// Samples disk space and delta read/write bytes per second.
    public func sample() -> DiskMetrics {
        let (freeBytes, totalBytes) = readVolumeCapacity()
        let usedBytes = totalBytes > freeBytes ? (totalBytes - freeBytes) : 0
        let usedPercent: Double
        if totalBytes > 0 {
            usedPercent = min(100.0, max(0.0, (Double(usedBytes) / Double(totalBytes)) * 100.0))
        } else {
            usedPercent = 0.0
        }

        let (readPerSec, writePerSec) = readIOThroughput()

        return DiskMetrics(
            freeBytes: freeBytes,
            totalBytes: totalBytes,
            usedPercent: usedPercent,
            readBytesPerSec: readPerSec,
            writeBytesPerSec: writePerSec
        )
    }

    private func readVolumeCapacity() -> (free: UInt64, total: UInt64) {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey
        ]

        guard let values = try? rootURL.resourceValues(forKeys: keys) else {
            return (0, 0)
        }

        let total = UInt64(max(0, values.volumeTotalCapacity ?? 0))
        let free: UInt64
        if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
            free = UInt64(important)
        } else if let available = values.volumeAvailableCapacity, available >= 0 {
            free = UInt64(available)
        } else {
            free = 0
        }

        return (min(free, total > 0 ? total : free), total)
    }

    private func readIOThroughput() -> (readBytesPerSec: Double, writeBytesPerSec: Double) {
        let (totalRead, totalWrite) = queryBlockStorageTotals()
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        defer { lock.unlock() }

        defer {
            previousBaseline = IOBaseline(
                bytesRead: totalRead,
                bytesWritten: totalWrite,
                timestamp: now
            )
        }

        guard let prev = previousBaseline else {
            return (0.0, 0.0)
        }

        let elapsed = now - prev.timestamp
        guard elapsed > 0.01 else {
            return (0.0, 0.0)
        }

        let deltaRead = totalRead >= prev.bytesRead ? (totalRead - prev.bytesRead) : 0
        let deltaWrite = totalWrite >= prev.bytesWritten ? (totalWrite - prev.bytesWritten) : 0

        return (Double(deltaRead) / elapsed, Double(deltaWrite) / elapsed)
    }

    private func queryBlockStorageTotals() -> (bytesRead: UInt64, bytesWritten: UInt64) {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else {
            return (0, 0)
        }

        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }

        var sumRead: UInt64 = 0
        var sumWrite: UInt64 = 0

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            if let statsRef = IORegistryEntryCreateCFProperty(
                service,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            ) {
                let statsObj = statsRef.takeRetainedValue()
                if let stats = statsObj as? [String: Any] {
                    if let readNum = stats["Bytes (Read)"] as? NSNumber {
                        sumRead &+= readNum.uint64Value
                    }
                    if let writeNum = stats["Bytes (Write)"] as? NSNumber {
                        sumWrite &+= writeNum.uint64Value
                    }
                }
            }
        }

        return (sumRead, sumWrite)
    }
}
