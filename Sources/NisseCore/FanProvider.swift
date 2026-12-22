import Foundation

/// Errors emitted while applying fan modes through the privileged fan helper.
public enum FanControlError: Error, LocalizedError, Sendable, Equatable {
    case helperNotFound
    case userCanceled
    case helperFailed(String)

    public var errorDescription: String? {
        switch self {
        case .helperNotFound:
            return "Fan helper binary not found."
        case .userCanceled:
            return "Administrator authentication canceled."
        case .helperFailed(let detail):
            return detail.isEmpty ? "Failed to apply fan mode." : detail
        }
    }
}

/// Reads live SMC fan telemetry and invokes the privileged fan helper for mode changes.
public final class FanProvider: @unchecked Sendable {
    private static let appleScriptSource = """
    on run argv
        do shell script (quoted form of (item 1 of argv)) & " " & (quoted form of (item 2 of argv)) with administrator privileges
    end run
    """

    private final class OSAScriptProcessState: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private var resumed = false
        private var stderrData = Data()
        private var terminationStatus: Int32 = -1

        func registerAndCheckCancelled(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            self.process = process
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let runningProcess = process
            lock.unlock()

            if let runningProcess, runningProcess.isRunning {
                runningProcess.terminate()
            }
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func setStderrData(_ data: Data) {
            lock.lock()
            stderrData = data
            lock.unlock()
        }

        func setTerminationStatus(_ status: Int32) {
            lock.lock()
            terminationStatus = status
            lock.unlock()
        }

        func snapshotCompletion() -> (cancelled: Bool, status: Int32, stderrData: Data) {
            lock.lock()
            defer { lock.unlock() }
            return (cancelled, terminationStatus, stderrData)
        }

        func resumeOnce(
            _ continuation: CheckedContinuation<Result<Void, FanControlError>, Never>,
            with result: Result<Void, FanControlError>
        ) {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            lock.unlock()
            continuation.resume(returning: result)
        }
    }

    private let lock = NSLock()
    private let smcClient: SMCClient
    private var requestedManualMode: FanMode?

    public init(smcClient: SMCClient = SMCClient()) {
        self.smcClient = smcClient
    }

    /// Reads current fan telemetry from AppleSMC.
    public func sample(isApplyingMode: Bool = false, lastError: String? = nil) -> FanMetrics {
        let info = smcClient.readFanInfo()
        guard info.fanCount > 0, let primaryFan = info.fans.first else {
            return FanMetrics(
                isAvailable: false,
                fanCount: 0,
                currentRPM: 0,
                minRPM: 0,
                maxRPM: 0,
                speedPercent: 0,
                mode: .auto,
                statusDescription: "No active fans",
                isApplyingMode: isApplyingMode,
                lastError: lastError
            )
        }

        let currentRPM = primaryFan.actualRPM
        let minRPM = primaryFan.minRPM
        let maxRPM = max(primaryFan.maxRPM, primaryFan.minRPM)

        let speedPercent: Double
        if maxRPM > 0 {
            speedPercent = min(100.0, max(0.0, (Double(currentRPM) / Double(maxRPM)) * 100.0))
        } else {
            speedPercent = 0.0
        }

        lock.lock()
        let rememberedManual = requestedManualMode
        lock.unlock()

        let resolvedMode: FanMode
        if primaryFan.modeRaw == 0 {
            resolvedMode = .auto
        } else if let rememberedManual, rememberedManual != .auto {
            resolvedMode = rememberedManual
        } else if maxRPM > minRPM {
            let ratio = Double(currentRPM - minRPM) / Double(maxRPM - minRPM)
            resolvedMode = ratio >= 0.85 ? .max : .cool
        } else {
            resolvedMode = .cool
        }

        let statusDescription: String
        switch resolvedMode {
        case .auto:
            statusDescription = "Managed by macOS"
        case .cool:
            statusDescription = "Cool preset (70%)"
        case .max:
            statusDescription = "Max speed preset"
        }

        return FanMetrics(
            isAvailable: true,
            fanCount: info.fanCount,
            currentRPM: currentRPM,
            minRPM: minRPM,
            maxRPM: maxRPM,
            speedPercent: speedPercent,
            mode: resolvedMode,
            statusDescription: statusDescription,
            isApplyingMode: isApplyingMode,
            lastError: lastError
        )
    }

    /// Locates the privileged fan helper executable across app bundle and SwiftPM build paths.
    public func locateHelperPath() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        // 1. Embedded helper inside a packaged .app bundle.
        candidates.append(Bundle.main.bundlePath + "/Contents/Helpers/nisse-fan-helper")

        // 2. Sibling binary next to the current executable.
        if let execPath = Bundle.main.executablePath {
            let execDir = URL(fileURLWithPath: execPath).deletingLastPathComponent().path
            candidates.append(execDir + "/NisseFanHelper")
            candidates.append(execDir + "/nisse-fan-helper")
        }

        #if DEBUG
        // 3. SwiftPM build outputs relative to current working directory (debug builds only).
        let cwd = fm.currentDirectoryPath
        candidates.append(cwd + "/.build/release/NisseFanHelper")
        candidates.append(cwd + "/.build/debug/NisseFanHelper")
        #endif

        for path in candidates where fm.isExecutableFile(atPath: path) {
            let url = URL(fileURLWithPath: path)
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return path
            }
        }
        return nil
    }

    /// Applies the requested fan mode asynchronously using `osascript` privilege escalation.
    public func setMode(_ mode: FanMode) async -> Result<Void, FanControlError> {
        guard let helperPath = locateHelperPath() else {
            return .failure(.helperNotFound)
        }

        let result = await runOSAScript(helperPath: helperPath, mode: mode)
        if !Task.isCancelled, case .success = result {
            lock.withLock {
                requestedManualMode = (mode == .auto) ? nil : mode
            }
        }
        return result
    }

    static func appleScriptArguments(helperPath: String, mode: FanMode) -> [String] {
        [
            "-e",
            appleScriptSource,
            "--",
            helperPath,
            mode.rawValue
        ]
    }

    private func runOSAScript(helperPath: String, mode: FanMode) async -> Result<Void, FanControlError> {
        let state = OSAScriptProcessState()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || state.isCancelled {
                    state.resumeOnce(continuation, with: .failure(.userCanceled))
                    return
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = Self.appleScriptArguments(helperPath: helperPath, mode: mode)

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                if state.registerAndCheckCancelled(process) {
                    state.resumeOnce(continuation, with: .failure(.userCanceled))
                    return
                }

                let group = DispatchGroup()
                group.enter()
                process.terminationHandler = { terminated in
                    state.setTerminationStatus(terminated.terminationStatus)
                    group.leave()
                }

                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    group.leave()
                    state.resumeOnce(continuation, with: .failure(.helperFailed(error.localizedDescription)))
                    return
                }

                if state.isCancelled && process.isRunning {
                    process.terminate()
                }

                // Drain stdout and stderr concurrently to prevent pipe buffer deadlocks.
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    _ = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    state.setStderrData(data)
                    group.leave()
                }

                group.notify(queue: .global(qos: .userInitiated)) {
                    let snapshot = state.snapshotCompletion()
                    if snapshot.cancelled {
                        state.resumeOnce(continuation, with: .failure(.userCanceled))
                        return
                    }

                    if snapshot.status == 0 {
                        state.resumeOnce(continuation, with: .success(()))
                        return
                    }

                    let stderrText = String(decoding: snapshot.stderrData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    if stderrText.contains("-128") || stderrText.localizedCaseInsensitiveContains("User canceled") {
                        state.resumeOnce(continuation, with: .failure(.userCanceled))
                        return
                    }

                    let conciseError = Self.conciseErrorMessage(from: stderrText)
                    state.resumeOnce(continuation, with: .failure(.helperFailed(conciseError)))
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static func conciseErrorMessage(from stderr: String) -> String {
        guard !stderr.isEmpty else {
            return "Fan helper exited with an error."
        }
        let firstLine = stderr.split(whereSeparator: \.isNewline).first.map(String.init) ?? stderr
        return String(firstLine.prefix(140))
    }
}
