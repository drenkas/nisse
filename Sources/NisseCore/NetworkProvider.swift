import Darwin
import Foundation

/// Samples active primary network interface throughput and maintains 30-sample sparkline histories.
public final class NetworkProvider: @unchecked Sendable {
    private struct InterfaceSample {
        let name: String
        let ibytes: UInt64
        let obytes: UInt64
        let timestamp: TimeInterval
    }

    private static let excludedPrefixes = [
        "awdl", "llw", "utun", "lo", "bridge", "anpi", "ap", "gif", "stf", "XHC", "pktap"
    ]

    private let lock = NSLock()
    private var previousSample: InterfaceSample?
    private var downloadHistory = RingBuffer<Double>(capacity: 30)
    private var uploadHistory = RingBuffer<Double>(capacity: 30)

    public init() {}

    /// Samples the primary active network interface and updates download/upload histories.
    public func sample() -> NetworkMetrics {
        let candidates = readActiveInterfaces()
        let selected = Self.selectPrimaryInterface(from: candidates)
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        defer { lock.unlock() }

        guard let selected else {
            downloadHistory.append(0.0)
            uploadHistory.append(0.0)
            return NetworkMetrics(
                interfaceName: "en0",
                displayName: "Wi-Fi",
                downloadBytesPerSec: 0.0,
                uploadBytesPerSec: 0.0,
                downloadHistory: downloadHistory.elements,
                uploadHistory: uploadHistory.elements
            )
        }

        var downloadRate = 0.0
        var uploadRate = 0.0

        if let prev = previousSample, prev.name == selected.name {
            let elapsed = now - prev.timestamp
            if elapsed > 0.01 {
                // Guard against counter wraps or interface resets.
                if selected.ibytes >= prev.ibytes {
                    downloadRate = Double(selected.ibytes - prev.ibytes) / elapsed
                }
                if selected.obytes >= prev.obytes {
                    uploadRate = Double(selected.obytes - prev.obytes) / elapsed
                }
            }
        }

        previousSample = InterfaceSample(
            name: selected.name,
            ibytes: selected.ibytes,
            obytes: selected.obytes,
            timestamp: now
        )

        downloadHistory.append(downloadRate)
        uploadHistory.append(uploadRate)

        return NetworkMetrics(
            interfaceName: selected.name,
            displayName: Self.displayName(for: selected.name),
            downloadBytesPerSec: downloadRate,
            uploadBytesPerSec: uploadRate,
            downloadHistory: downloadHistory.elements,
            uploadHistory: uploadHistory.elements
        )
    }

    private struct InterfaceCounters {
        let name: String
        let ibytes: UInt64
        let obytes: UInt64
    }

    private func readActiveInterfaces() -> [InterfaceCounters] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(firstAddr) }

        var results: [InterfaceCounters] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
        let loopbackFlag = UInt32(IFF_LOOPBACK)

        while let ptr = cursor {
            let ifa = ptr.pointee
            cursor = ifa.ifa_next

            guard
                let addr = ifa.ifa_addr,
                addr.pointee.sa_family == UInt8(AF_LINK),
                (ifa.ifa_flags & requiredFlags) == requiredFlags,
                (ifa.ifa_flags & loopbackFlag) == 0,
                let nameCStr = ifa.ifa_name,
                let dataPtr = ifa.ifa_data
            else {
                continue
            }

            let name = String(cString: nameCStr)
            if Self.isExcluded(name) {
                continue
            }

            let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            results.append(
                InterfaceCounters(
                    name: name,
                    ibytes: UInt64(ifData.ifi_ibytes),
                    obytes: UInt64(ifData.ifi_obytes)
                )
            )
        }

        return results
    }

    private static func isExcluded(_ name: String) -> Bool {
        for prefix in excludedPrefixes {
            if name.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private static func selectPrimaryInterface(from interfaces: [InterfaceCounters]) -> InterfaceCounters? {
        guard !interfaces.isEmpty else { return nil }

        // Prefer en0 when it has traffic or is the only en* interface; otherwise pick busiest en*.
        let ethernetLike = interfaces.filter { $0.name.hasPrefix("en") }
        if let busiestEn = ethernetLike.max(by: { ($0.ibytes + $0.obytes) < ($1.ibytes + $1.obytes) }),
           (busiestEn.ibytes + busiestEn.obytes) > 0
        {
            return busiestEn
        }
        if let en0 = ethernetLike.first(where: { $0.name == "en0" }) {
            return en0
        }
        if let firstEn = ethernetLike.first {
            return firstEn
        }
        return interfaces.max(by: { ($0.ibytes + $0.obytes) < ($1.ibytes + $1.obytes) })
    }

    static func displayName(for interfaceName: String) -> String {
        if interfaceName == "en0" {
            return "Wi-Fi"
        }
        if interfaceName.hasPrefix("en") {
            return "Ethernet"
        }
        return interfaceName
    }
}
