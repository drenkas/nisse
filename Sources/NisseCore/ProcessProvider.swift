import AppKit
import Darwin
import Foundation

/// Samples running macOS processes using libproc (`proc_listallpids` / `proc_pidinfo`)
/// with accurate Mach-timebase delta CPU percentages, app-level grouping, and process control helpers.
public final class ProcessProvider: @unchecked Sendable {
    private struct ProcessKey: Hashable {
        let pid: Int32
        let startTimeSec: UInt64
        let startTimeUsec: UInt64
    }

    /// Raw per-PID sample used internally before grouping and aggregation.
    struct RawProcessSample: Sendable {
        let pid: Int32
        let uid: uid_t
        let name: String
        let executablePath: String
        let memoryBytes: UInt64
        let cpuPercent: Double
    }

    /// Allow up to 15 seconds between samples so 4s periodic ticks and short hover pauses preserve CPU deltas.
    private static let maxBaselineAgeNs: UInt64 = 15_000_000_000
    /// Matches `PROC_PIDPATHINFO_MAXSIZE` (`4 * MAXPATHLEN`), which is not imported as a Swift constant.
    private static let pidPathBufferSize: Int = Int(MAXPATHLEN) * 4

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

    /// Extracts the outermost `.app` bundle path from an executable path, or returns `nil` for non-app binaries.
    public static func outermostAppBundlePath(from executablePath: String) -> String? {
        guard !executablePath.isEmpty else { return nil }
        let components = executablePath.split(separator: "/", omittingEmptySubsequences: false)
        var built = ""
        for (index, component) in components.enumerated() {
            if index > 0 {
                built.append("/")
            }
            built.append(contentsOf: component)
            if component.count > 4 && component.lowercased().hasSuffix(".app") {
                return built
            }
        }
        return nil
    }

    /// Derives a clean display name from an `.app` bundle path by stripping the `.app` suffix.
    public static func appDisplayName(forBundlePath bundlePath: String) -> String {
        let lastComponent = (bundlePath as NSString).lastPathComponent
        if lastComponent.count > 4 && lastComponent.lowercased().hasSuffix(".app") {
            return String(lastComponent.dropLast(4))
        }
        return lastComponent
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

    /// Samples running processes, groups helper processes under their outermost `.app` bundle,
    /// sorts by the specified criterion, and returns the top `limit` entries.
    public func sampleTopProcesses(sortedBy sortField: ProcessSortField, limit: Int = 6) -> [ProcessEntry] {
        sampleTopProcessesWithDeltaInfo(sortedBy: sortField, limit: limit).entries
    }

    /// Samples running processes and reports whether a valid CPU delta baseline was available.
    func sampleTopProcessesWithDeltaInfo(
        sortedBy sortField: ProcessSortField,
        limit: Int = 6
    ) -> (entries: [ProcessEntry], hasCPUDelta: Bool) {
        let pids = listAllPIDs()
        guard !pids.isEmpty else { return ([], false) }

        let pidCount = pids.count
        let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        lock.lock()
        let prevMap = previousCPUTimesNs
        let prevTimeNs = previousSampleTimeNs
        lock.unlock()

        let rawElapsedNs: UInt64 = (prevTimeNs > 0 && nowNs > prevTimeNs) ? (nowNs - prevTimeNs) : 0
        let elapsedNs: UInt64 = rawElapsedNs <= Self.maxBaselineAgeNs ? rawElapsedNs : 0
        let hasCPUDelta = elapsedNs > 0 && !prevMap.isEmpty

        var nextMap: [ProcessKey: UInt64] = [:]
        nextMap.reserveCapacity(pidCount)

        var rawSamples: [RawProcessSample] = []
        rawSamples.reserveCapacity(pidCount)

        let bsdInfoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        var pathBuffer = [CChar](repeating: 0, count: Self.pidPathBufferSize)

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

            let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            let executablePath: String
            if pathLength > 0 {
                executablePath = pathBuffer.withUnsafeBufferPointer { buf in
                    let bytes = UnsafeRawBufferPointer(buf).prefix(Int(pathLength))
                    return String(decoding: bytes, as: UTF8.self)
                }
            } else {
                executablePath = ""
            }

            rawSamples.append(
                RawProcessSample(
                    pid: pid,
                    uid: bsdInfo.pbi_uid,
                    name: rawName,
                    executablePath: executablePath,
                    memoryBytes: taskInfo.pti_resident_size,
                    cpuPercent: cpuPercent.isFinite ? max(0.0, cpuPercent) : 0.0
                )
            )
        }

        lock.lock()
        previousCPUTimesNs = nextMap
        previousSampleTimeNs = nowNs
        lock.unlock()

        let entries = Self.aggregate(
            rawSamples,
            currentUID: currentUID,
            sortedBy: sortField,
            limit: limit,
            localizedNameForPID: { pid in
                NSRunningApplication(processIdentifier: pid)?.localizedName
            }
        )
        return (entries, hasCPUDelta)
    }

    /// Groups raw process samples by outermost `.app` bundle or process name, aggregates CPU and memory,
    /// sorts by the requested field, and resolves localized GUI app names for the top `limit` entries.
    static func aggregate(
        _ samples: [RawProcessSample],
        currentUID: uid_t,
        sortedBy sortField: ProcessSortField,
        limit: Int,
        localizedNameForPID: (Int32) -> String? = { _ in nil }
    ) -> [ProcessEntry] {
        struct GroupBucket {
            let bundlePath: String?
            let fallbackName: String
            var members: [RawProcessSample]
        }

        var buckets: [String: GroupBucket] = [:]
        buckets.reserveCapacity(samples.count)

        for sample in samples {
            if let bundlePath = outermostAppBundlePath(from: sample.executablePath) {
                let key = "app:\(sample.uid):\(bundlePath)"
                if buckets[key] != nil {
                    buckets[key]?.members.append(sample)
                } else {
                    buckets[key] = GroupBucket(
                        bundlePath: bundlePath,
                        fallbackName: appDisplayName(forBundlePath: bundlePath),
                        members: [sample]
                    )
                }
            } else {
                let key = "proc:\(sample.uid):\(sample.name)"
                if buckets[key] != nil {
                    buckets[key]?.members.append(sample)
                } else {
                    buckets[key] = GroupBucket(
                        bundlePath: nil,
                        fallbackName: sample.name,
                        members: [sample]
                    )
                }
            }
        }

        struct PendingEntry {
            let entry: ProcessEntry
            let mainAppPID: Int32?
        }

        var pending: [PendingEntry] = []
        pending.reserveCapacity(buckets.count)

        for bucket in buckets.values {
            guard !bucket.members.isEmpty else { continue }

            var totalMemory: UInt64 = 0
            var totalCPU: Double = 0.0
            for member in bucket.members {
                let (sum, overflow) = totalMemory.addingReportingOverflow(member.memoryBytes)
                totalMemory = overflow ? UInt64.max : sum
                if member.cpuPercent.isFinite && member.cpuPercent > 0 {
                    totalCPU += member.cpuPercent
                }
            }

            let primary: RawProcessSample
            let mainAppPID: Int32?
            if let bundlePath = bucket.bundlePath {
                let mainPrefix = bundlePath + "/Contents/MacOS/"
                let mainCandidates = bucket.members.filter { $0.executablePath.hasPrefix(mainPrefix) }
                if let mainProcess = mainCandidates.min(by: { $0.pid < $1.pid }) {
                    primary = mainProcess
                    mainAppPID = mainProcess.pid
                } else {
                    primary = bucket.members.max(by: { lhs, rhs in
                        if lhs.memoryBytes != rhs.memoryBytes {
                            return lhs.memoryBytes < rhs.memoryBytes
                        }
                        return lhs.pid > rhs.pid
                    }) ?? bucket.members[0]
                    mainAppPID = nil
                }
            } else {
                primary = bucket.members.max(by: { lhs, rhs in
                    if lhs.memoryBytes != rhs.memoryBytes {
                        return lhs.memoryBytes < rhs.memoryBytes
                    }
                    return lhs.pid > rhs.pid
                }) ?? bucket.members[0]
                mainAppPID = nil
            }

            var memberPIDs: [Int32] = [primary.pid]
            var seenPIDs: Set<Int32> = [primary.pid]
            let otherMembers = bucket.members
                .filter { $0.pid != primary.pid }
                .sorted { lhs, rhs in
                    if lhs.memoryBytes != rhs.memoryBytes {
                        return lhs.memoryBytes > rhs.memoryBytes
                    }
                    return lhs.pid < rhs.pid
                }
            for member in otherMembers where seenPIDs.insert(member.pid).inserted {
                memberPIDs.append(member.pid)
            }

            let entry = ProcessEntry(
                pid: primary.pid,
                name: bucket.fallbackName,
                memoryBytes: totalMemory,
                cpuPercent: totalCPU.isFinite ? max(0.0, totalCPU) : 0.0,
                isOwnUser: primary.uid == currentUID,
                processCount: memberPIDs.count,
                memberPIDs: memberPIDs
            )
            pending.append(PendingEntry(entry: entry, mainAppPID: mainAppPID))
        }

        let sortedPending: [PendingEntry]
        switch sortField {
        case .cpu:
            sortedPending = pending.sorted { lhs, rhs in
                if lhs.entry.cpuPercent != rhs.entry.cpuPercent {
                    return lhs.entry.cpuPercent > rhs.entry.cpuPercent
                }
                return lhs.entry.memoryBytes > rhs.entry.memoryBytes
            }
        case .memory:
            sortedPending = pending.sorted { lhs, rhs in
                if lhs.entry.memoryBytes != rhs.entry.memoryBytes {
                    return lhs.entry.memoryBytes > rhs.entry.memoryBytes
                }
                return lhs.entry.cpuPercent > rhs.entry.cpuPercent
            }
        }

        let top = sortedPending.prefix(max(1, limit))

        // Refine display names with localized GUI app names only for the top few app entries.
        return top.map { item in
            if let mainPID = item.mainAppPID,
               let localized = localizedNameForPID(mainPID),
               !localized.isEmpty
            {
                return ProcessEntry(
                    pid: item.entry.pid,
                    name: localized,
                    memoryBytes: item.entry.memoryBytes,
                    cpuPercent: item.entry.cpuPercent,
                    isOwnUser: item.entry.isOwnUser,
                    processCount: item.entry.processCount,
                    memberPIDs: item.entry.memberPIDs
                )
            }
            return item.entry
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

    /// Terminates a single process using `NSRunningApplication.terminate()` for non-force GUI apps,
    /// falling back to `SIGTERM` or `SIGKILL`.
    public func terminateProcess(pid: Int32, force: Bool) -> Result<Void, Error> {
        terminateProcessGroup(pids: [pid], primaryPID: pid, force: force)
    }

    /// Terminates a grouped application or set of processes.
    /// Rejects termination if `primaryPID` or any member PID matches Nisse's own PID.
    public func terminateProcessGroup(pids: [Int32], primaryPID: Int32, force: Bool) -> Result<Void, Error> {
        guard primaryPID > 0 else {
            return .failure(MetricsStoreError.processNotFound(primaryPID))
        }

        let selfPID = getpid()
        guard primaryPID != selfPID && !pids.contains(selfPID) else {
            return .failure(MetricsStoreError.cannotTerminateSelf)
        }

        if !force, let app = NSRunningApplication(processIdentifier: primaryPID) {
            if app.terminate() {
                return .success(())
            }
        }

        var uniquePIDs: [Int32] = [primaryPID]
        var seen: Set<Int32> = [primaryPID]
        for pid in pids where pid > 0 && seen.insert(pid).inserted {
            uniquePIDs.append(pid)
        }

        let signal: Int32 = force ? SIGKILL : SIGTERM
        var succeededCount = 0
        var esrchCount = 0
        var epermCount = 0
        var firstOtherError: (pid: Int32, code: Int32)?

        for pid in uniquePIDs {
            if Darwin.kill(pid, signal) == 0 {
                succeededCount += 1
            } else {
                let err = errno
                switch err {
                case ESRCH:
                    esrchCount += 1
                case EPERM:
                    epermCount += 1
                default:
                    if firstOtherError == nil {
                        firstOtherError = (pid, err)
                    }
                }
            }
        }

        if succeededCount > 0 {
            return .success(())
        }
        if epermCount > 0 && firstOtherError == nil {
            return .failure(MetricsStoreError.permissionDenied(primaryPID))
        }
        if esrchCount == uniquePIDs.count {
            return .failure(MetricsStoreError.processNotFound(primaryPID))
        }
        if let other = firstOtherError {
            return .failure(MetricsStoreError.terminationFailed(other.pid, other.code))
        }
        return .failure(MetricsStoreError.processNotFound(primaryPID))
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
