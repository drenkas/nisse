import AppKit
import Darwin
import Foundation

/// Samples running macOS processes using libproc (`proc_listallpids` / `proc_pidinfo`)
/// with accurate Mach-timebase delta CPU percentages and process control helpers.
public final class ProcessProvider: @unchecked Sendable {
    private struct ProcessKey: Hashable {
        let pid: Int32
        let startTimeSec: UInt64
        let startTimeUsec: UInt64
    }

    private static let maxBaselineAgeNs: UInt64 = 5_000_000_000

    private let lock = NSLock()
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private let currentUID: uid_t

    private var previousCPUTimesNs: [ProcessKey: UInt64] = [:]
    private var previousSampleTimeNs: UInt64 = 0

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        self.timebaseNumer = UInt64(info.numer > 0 ? info.numer : 1)
        self.timebaseDenom = UInt64(info.denom > 0 ? info.denom : 1)
        self.currentUID = getuid()
    }

    /// Clears the stored CPU time baseline so the next sample does not compute stale averages.
    public func resetBaseline() {
        lock.lock()
        previousCPUTimesNs.removeAll()
        previousSampleTimeNs = 0
        lock.unlock()
    }

    /// Returns all currently active PIDs reported by `proc_listallpids`.
    func listAllPIDs() -> [pid_t] {
        // `proc_listallpids(nil, 0)` returns the number of PIDs, not bytes.
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(estimatedCount) + 64)
        let bufferByteSize = Int32(pids.count * MemoryLayout<pid_t>.stride)
        // `proc_listallpids` returns the number of PIDs filled into the buffer.
        let actualCount = proc_listallpids(&pids, bufferByteSize)
        guard actualCount > 0 else { return [] }

        let pidCount = min(pids.count, Int(actualCount))
        return Array(pids.prefix(pidCount))
    }

    /// Samples running processes, sorts by the specified criterion, and returns the top `limit` entries.
    public func sampleTopProcesses(sortedBy sortField: ProcessSortField, limit: Int = 6) -> [ProcessEntry] {
        let pids = listAllPIDs()
        guard !pids.isEmpty else { return [] }

        let pidCount = pids.count
        let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        lock.lock()
        let prevMap = previousCPUTimesNs
        let prevTimeNs = previousSampleTimeNs
        lock.unlock()

        let rawElapsedNs: UInt64 = (prevTimeNs > 0 && nowNs > prevTimeNs) ? (nowNs - prevTimeNs) : 0
        let elapsedNs: UInt64 = rawElapsedNs <= Self.maxBaselineAgeNs ? rawElapsedNs : 0

        var nextMap: [ProcessKey: UInt64] = [:]
        nextMap.reserveCapacity(pidCount)

        var entries: [ProcessEntry] = []
        entries.reserveCapacity(pidCount)

        let bsdInfoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.stride)

        for index in 0..<pidCount {
            let pid = pids[index]
            guard pid > 0 else { continue }

            var bsdInfo = proc_bsdinfo()
            let bsdBytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdInfoSize)
            guard bsdBytes == bsdInfoSize else { continue }

            var taskInfo = proc_taskinfo()
            let taskBytes = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskInfoSize)
            guard taskBytes == taskInfoSize else { continue }

            let key = ProcessKey(
                pid: pid,
                startTimeSec: bsdInfo.pbi_start_tvsec,
                startTimeUsec: bsdInfo.pbi_start_tvusec
            )

            let totalMachTime = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            let totalNs = machTimeToNanoseconds(totalMachTime)
            nextMap[key] = totalNs

            let cpuPercent: Double
            if elapsedNs > 0, let prevNs = prevMap[key], totalNs >= prevNs {
                let deltaNs = totalNs - prevNs
                cpuPercent = (Double(deltaNs) / Double(elapsedNs)) * 100.0
            } else {
                cpuPercent = 0.0
            }

            let rawName = Self.extractProcessName(from: bsdInfo)
            guard !rawName.isEmpty else { continue }

            entries.append(
                ProcessEntry(
                    pid: pid,
                    name: rawName,
                    memoryBytes: taskInfo.pti_resident_size,
                    cpuPercent: cpuPercent.isFinite ? max(0.0, cpuPercent) : 0.0,
                    isOwnUser: bsdInfo.pbi_uid == currentUID
                )
            )
        }

        lock.lock()
        previousCPUTimesNs = nextMap
        previousSampleTimeNs = nowNs
        lock.unlock()

        let sorted = Self.sort(entries, by: sortField)
        let top = Array(sorted.prefix(max(1, limit)))

        // Refine display names with localized GUI app names only for the top few entries.
        return top.map { entry in
            if let localized = NSRunningApplication(processIdentifier: entry.pid)?.localizedName,
               !localized.isEmpty
            {
                return ProcessEntry(
                    pid: entry.pid,
                    name: localized,
                    memoryBytes: entry.memoryBytes,
                    cpuPercent: entry.cpuPercent,
                    isOwnUser: entry.isOwnUser
                )
            }
            return entry
        }
    }

    /// Re-sorts an existing list of process entries by the requested field.
    public static func sort(_ entries: [ProcessEntry], by sortField: ProcessSortField) -> [ProcessEntry] {
        switch sortField {
        case .cpu:
            return entries.sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent {
                    return lhs.cpuPercent > rhs.cpuPercent
                }
                return lhs.memoryBytes > rhs.memoryBytes
            }
        case .memory:
            return entries.sorted { lhs, rhs in
                if lhs.memoryBytes != rhs.memoryBytes {
                    return lhs.memoryBytes > rhs.memoryBytes
                }
                return lhs.cpuPercent > rhs.cpuPercent
            }
        }
    }

    /// Terminates a process using `NSRunningApplication.terminate()` for non-force GUI apps,
    /// falling back to `SIGTERM` or `SIGKILL`.
    public func terminateProcess(pid: Int32, force: Bool) -> Result<Void, Error> {
        guard pid > 0 else {
            return .failure(MetricsStoreError.processNotFound(pid))
        }
        guard pid != getpid() else {
            return .failure(MetricsStoreError.cannotTerminateSelf)
        }

        if !force, let app = NSRunningApplication(processIdentifier: pid) {
            if app.terminate() {
                return .success(())
            }
        }

        let signal: Int32 = force ? SIGKILL : SIGTERM
        if Darwin.kill(pid, signal) == 0 {
            return .success(())
        }

        let err = errno
        switch err {
        case ESRCH:
            return .failure(MetricsStoreError.processNotFound(pid))
        case EPERM:
            return .failure(MetricsStoreError.permissionDenied(pid))
        default:
            return .failure(MetricsStoreError.terminationFailed(pid, err))
        }
    }

    /// Copies a process ID to the system pasteboard.
    public func copyPID(_ pid: Int32) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(String(pid), forType: .string)
    }

    private func machTimeToNanoseconds(_ machTime: UInt64) -> UInt64 {
        if timebaseNumer == timebaseDenom {
            return machTime
        }
        // Use 128-bit multiplication to avoid overflow on long-running processes.
        let product = machTime.multipliedFullWidth(by: timebaseNumer)
        let (quotient, _) = timebaseDenom.dividingFullWidth(product)
        return quotient
    }

    private static func extractProcessName(from bsdInfo: proc_bsdinfo) -> String {
        var nameCopy = bsdInfo.pbi_name
        let longName = withUnsafeBytes(of: &nameCopy) { rawBuffer -> String in
            let bytes = rawBuffer.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        if !longName.isEmpty {
            return longName
        }

        var commCopy = bsdInfo.pbi_comm
        return withUnsafeBytes(of: &commCopy) { rawBuffer -> String in
            let bytes = rawBuffer.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}
