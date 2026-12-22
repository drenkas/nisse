import Darwin
import Foundation

/// Samples active primary network interface throughput and maintains 30-sample sparkline histories.
public final class NetworkProvider: @unchecked Sendable {
    private struct InterfaceSample {
        let name: String
        let ibytes: UInt64
        let obytes: UInt64
        let is64Bit: Bool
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
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        defer { lock.unlock() }

        let selected = Self.selectPrimaryInterface(from: candidates, previousName: previousSample?.name)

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

        if let prev = previousSample, prev.name == selected.name, prev.is64Bit == selected.is64Bit {
            let elapsed = now - prev.timestamp
            if elapsed > 0.01 {
                let dIn = Self.byteDelta(current: selected.ibytes, previous: prev.ibytes, is64Bit: selected.is64Bit)
                let dOut = Self.byteDelta(current: selected.obytes, previous: prev.obytes, is64Bit: selected.is64Bit)
                downloadRate = Double(dIn) / elapsed
                uploadRate = Double(dOut) / elapsed
            }
        }

        previousSample = InterfaceSample(
            name: selected.name,
            ibytes: selected.ibytes,
            obytes: selected.obytes,
            is64Bit: selected.is64Bit,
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

    static func byteDelta(current: UInt64, previous: UInt64, is64Bit: Bool) -> UInt64 {
        if is64Bit {
            return current >= previous ? (current - previous) : 0
        }
        // Handle 32-bit `if_data` counter wraparound cleanly using wrapping subtraction.
        let curr32 = UInt32(truncatingIfNeeded: current)
        let prev32 = UInt32(truncatingIfNeeded: previous)
        return UInt64(curr32 &- prev32)
    }

    private struct InterfaceCounters {
        let name: String
        let ibytes: UInt64
        let obytes: UInt64
        let is64Bit: Bool
    }

    private func readActiveInterfaces() -> [InterfaceCounters] {
        let interfaces64 = readActiveInterfaces64()
        if !interfaces64.isEmpty {
            return interfaces64
        }
        return readActiveInterfaces32Fallback()
    }

    /// Reads 64-bit interface byte counters via `NET_RT_IFLIST2` (`if_msghdr2` / `if_data64`),
    /// avoiding 32-bit counter wraparound at 4 GiB.
    private func readActiveInterfaces64() -> [InterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var bufferLength: size_t = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &bufferLength, nil, 0) == 0, bufferLength > 0 else {
            return []
        }

        var buffer = [UInt8](repeating: 0, count: bufferLength)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &bufferLength, nil, 0) == 0 else {
            return []
        }

        let requiredFlags = Int32(IFF_UP | IFF_RUNNING)
        let loopbackFlag = Int32(IFF_LOOPBACK)
        let msghdrSize = MemoryLayout<if_msghdr>.size
        let msghdr2Size = MemoryLayout<if_msghdr2>.size

        var results: [InterfaceCounters] = []
        var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))

        buffer.withUnsafeBytes { rawBuffer in
            var offset = 0
            while offset + msghdrSize <= bufferLength {
                let header = rawBuffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msgLen = Int(header.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= bufferLength else {
                    break
                }

                if Int32(header.ifm_type) == RTM_IFINFO2, msgLen >= msghdr2Size {
                    let ifm2 = rawBuffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = ifm2.ifm_flags
                    if (flags & requiredFlags) == requiredFlags && (flags & loopbackFlag) == 0 {
                        if if_indextoname(UInt32(ifm2.ifm_index), &nameBuf) != nil {
                            let name = String(decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                            if !name.isEmpty && !Self.isExcluded(name) {
                                results.append(
                                    InterfaceCounters(
                                        name: name,
                                        ibytes: ifm2.ifm_data.ifi_ibytes,
                                        obytes: ifm2.ifm_data.ifi_obytes,
                                        is64Bit: true
                                    )
                                )
                            }
                        }
                    }
                }

                offset += msgLen
            }
        }

        return results
    }

    private func readActiveInterfaces32Fallback() -> [InterfaceCounters] {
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
                    obytes: UInt64(ifData.ifi_obytes),
                    is64Bit: false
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

    private static func selectPrimaryInterface(
        from interfaces: [InterfaceCounters],
        previousName: String?
    ) -> InterfaceCounters? {
        guard !interfaces.isEmpty else { return nil }

        // Keep the previously selected interface if it is still up and active to prevent spurious switching.
        if let previousName, let previous = interfaces.first(where: { $0.name == previousName }) {
            if !previous.is64Bit || (previous.ibytes + previous.obytes) > 0 {
                return previous
            }
        }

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
