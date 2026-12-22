import Foundation
import IOKit

/// Samples GPU utilization, core count, temperature, power, and sparkline history via IOKit & SMC/HID.
public final class GPUProvider: @unchecked Sendable {
    private let lock = NSLock()
    private let smcClient: SMCClient
    private let hidTempReader: HIDTempReader
    private var history = RingBuffer<Double>(capacity: 30)
    private var cachedCoreCount: Int?

    public init(smcClient: SMCClient = SMCClient(), hidTempReader: HIDTempReader = HIDTempReader()) {
        self.smcClient = smcClient
        self.hidTempReader = hidTempReader
    }

    /// Returns the detected GPU core count from IOKit, caching the static value after first lookup.
    public func readGPUCoreCount() -> Int? {
        lock.lock()
        if let cached = cachedCoreCount {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let (_, cores) = queryIOAccelerator()
        if let cores {
            lock.lock()
            cachedCoreCount = cores
            lock.unlock()
        }
        return cores
    }

    /// Samples current GPU metrics and appends utilization to the 30-sample sparkline ring buffer.
    public func sample(cachedHIDTemp: Double? = nil) -> GPUMetrics {
        let temp = smcClient.readGPUTemperature()
            ?? cachedHIDTemp
            ?? hidTempReader.readTemperatures().gpuCelsius
        return sample(resolvedTemperature: temp)
    }

    /// Samples GPU metrics using a pre-resolved temperature value to avoid duplicate SMC/HID reads.
    func sample(resolvedTemperature: Double?) -> GPUMetrics {
        let (utilization, detectedCores) = queryIOAccelerator()
        let clampedUtil = min(100.0, max(0.0, utilization.isFinite ? utilization : 0.0))

        let powerWatts = smcClient.readGPUPowerWatts()

        lock.lock()
        if let detectedCores, cachedCoreCount == nil {
            cachedCoreCount = detectedCores
        }
        let cores = cachedCoreCount ?? detectedCores
        history.append(clampedUtil)
        let snapshotHistory = history.elements
        lock.unlock()

        return GPUMetrics(
            utilizationPercent: clampedUtil,
            temperatureCelsius: resolvedTemperature,
            powerWatts: powerWatts,
            coreCount: cores,
            status: LoadStatus.from(usagePercent: clampedUtil),
            history: snapshotHistory
        )
    }

    private func queryIOAccelerator() -> (utilization: Double, coreCount: Int?) {
        var bestUtilization: Double?
        var detectedCoreCount: Int?

        // Query IOAccelerator first (covers both Apple Silicon AGXAccelerator and Intel/AMD GPUs).
        for serviceClass in ["IOAccelerator", "AGXAccelerator"] {
            guard let matching = IOServiceMatching(serviceClass) else { continue }
            var iterator: io_iterator_t = 0
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            guard kr == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }

                var propertiesRef: Unmanaged<CFMutableDictionary>?
                let propResult = IORegistryEntryCreateCFProperties(
                    service,
                    &propertiesRef,
                    kCFAllocatorDefault,
                    0
                )
                guard propResult == KERN_SUCCESS, let props = propertiesRef?.takeRetainedValue() as? [String: Any] else {
                    continue
                }

                if detectedCoreCount == nil {
                    detectedCoreCount = Self.extractCoreCount(from: props)
                }

                if let stats = props["PerformanceStatistics"] as? [String: Any] {
                    if let util = Self.extractUtilization(from: stats) {
                        if let currentBest = bestUtilization {
                            bestUtilization = max(currentBest, util)
                        } else {
                            bestUtilization = util
                        }
                    }
                }
            }

            if bestUtilization != nil && detectedCoreCount != nil {
                break
            }
        }

        return (bestUtilization ?? 0.0, detectedCoreCount)
    }

    private static func extractUtilization(from stats: [String: Any]) -> Double? {
        let keys = [
            "Device Utilization %",
            "Renderer Utilization %",
            "Tiler Utilization %"
        ]
        for key in keys {
            if let number = stats[key] as? NSNumber {
                let value = number.doubleValue
                if value.isFinite {
                    return min(100.0, max(0.0, value))
                }
            }
        }
        return nil
    }

    private static func extractCoreCount(from props: [String: Any]) -> Int? {
        if let number = props["gpu-core-count"] as? NSNumber {
            let count = number.intValue
            return count > 0 ? count : nil
        }
        if let data = props["gpu-core-count"] as? Data, data.count >= 4 {
            let count = data.withUnsafeBytes { rawBuffer -> UInt32 in
                rawBuffer.loadUnaligned(as: UInt32.self)
            }
            return count > 0 ? Int(count) : nil
        }
        return nil
    }
}
