import CryptoKit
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
    public static let installedHelperPath = "/Library/PrivilegedHelperTools/com.nisse.fan-helper"
    public static let sudoersFilePath = "/private/etc/sudoers.d/nisse-fan-helper"

    private static let installAppleScriptSource = #"""
    on run argv
        set bundledPath to quoted form of (item 1 of argv)
        set userName to quoted form of (item 2 of argv)
        set fanMode to quoted form of (item 3 of argv)
        set helperDir to "/Library/PrivilegedHelperTools"
        set helperDst to "/Library/PrivilegedHelperTools/com.nisse.fan-helper"
        set sudoersDir to "/private/etc/sudoers.d"
        set sudoersDst to "/private/etc/sudoers.d/nisse-fan-helper"
        set cmd to "set -e; " & ¬
            "helperTmp=\"\"; tmp=\"\"; " & ¬
            "trap 'rm -f ${helperTmp:+\"$helperTmp\"} ${tmp:+\"$tmp\"}' EXIT; " & ¬
            "mkdir -p " & helperDir & " && chmod 1755 " & helperDir & "; " & ¬
            "helperTmp=$(mktemp /Library/PrivilegedHelperTools/.com.nisse.fan-helper.XXXXXX); " & ¬
            "cp " & bundledPath & " \"$helperTmp\" && " & ¬
            "chown root:wheel \"$helperTmp\" && " & ¬
            "chmod 0755 \"$helperTmp\" && " & ¬
            "mv -f \"$helperTmp\" " & helperDst & "; " & ¬
            "mkdir -p " & sudoersDir & "; " & ¬
            "tmp=$(mktemp /private/etc/sudoers.d/.nisse-fan-helper.XXXXXX); " & ¬
            "printf '%s ALL=(root) NOPASSWD: %s auto, %s cool, %s max\\n' " & userName & " " & helperDst & " " & helperDst & " " & helperDst & " > \"$tmp\"; " & ¬
            "chown root:wheel \"$tmp\" && chmod 0440 \"$tmp\"; " & ¬
            "/usr/sbin/visudo -cf \"$tmp\" >/dev/null; " & ¬
            "mv -f \"$tmp\" " & sudoersDst & "; " & ¬
            "trap - EXIT; " & ¬
            helperDst & " " & fanMode
        do shell script cmd with administrator privileges
    end run
    """#

    private struct SubprocessOutput: Sendable {
        let status: Int32
        let stderr: String
    }

    private enum SudoExecutionResult: Sendable {
        case success
        case passwordRequired
        case failed(FanControlError)
    }

    private final class SubprocessState: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private var resumed = false
        private var stderrData = Data()
        private var terminationStatus: Int32 = -1

        /// Registers a started process and returns `true` if cancellation was requested before or during startup.
        func markStarted(_ process: Process) -> Bool {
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
            _ continuation: CheckedContinuation<Result<SubprocessOutput, FanControlError>, Never>,
            with result: Result<SubprocessOutput, FanControlError>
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

    /// Applies the requested fan mode asynchronously.
    /// Uses the passwordless `sudo -n` fast path when the root-installed helper matches the bundled binary,
    /// falling back to a single administrator prompt that installs the helper, sudoers rule, and applies the mode.
    public func setMode(_ mode: FanMode) async -> Result<Void, FanControlError> {
        guard let bundledPath = locateHelperPath() else {
            return .failure(.helperNotFound)
        }

        let result: Result<Void, FanControlError>
        if isInstalledHelperReady(matchingBundledAt: bundledPath) {
            switch await runViaSudo(mode: mode) {
            case .success:
                result = .success(())
            case .passwordRequired:
                result = await installHelperAndRun(bundledPath: bundledPath, mode: mode)
            case .failed(let error):
                result = .failure(error)
            }
        } else {
            result = await installHelperAndRun(bundledPath: bundledPath, mode: mode)
        }

        if !Task.isCancelled, case .success = result {
            lock.withLock {
                requestedManualMode = (mode == .auto) ? nil : mode
            }
        }
        return result
    }

    /// Checks whether the installed root helper exists, has safe ownership/permissions,
    /// and matches the bundled helper's SHA-256 digest.
    func isInstalledHelperReady(matchingBundledAt bundledPath: String) -> Bool {
        let fm = FileManager.default
        let path = Self.installedHelperPath

        // `attributesOfItem` uses lstat and does not follow symlinks.
        guard let attributes = try? fm.attributesOfItem(atPath: path) else {
            return false
        }

        guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
            return false
        }

        guard
            (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == 0,
            (attributes[.groupOwnerAccountID] as? NSNumber)?.uint32Value == 0
        else {
            return false
        }

        guard let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value else {
            return false
        }

        // Reject group-writable or world-writable helper binaries.
        guard (permissions & 0o022) == 0 else {
            return false
        }

        guard fm.isExecutableFile(atPath: path) else {
            return false
        }

        return Self.filesHaveMatchingSHA256(path, bundledPath)
    }

    /// Validates that a macOS short username strictly matches `^[A-Za-z0-9_][A-Za-z0-9._-]*$`
    /// and is not the reserved sudoers keyword `ALL`.
    static func isValidUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username != "ALL" else { return false }
        guard let first = username.unicodeScalars.first,
              first != ".",
              first != "-"
        else {
            return false
        }
        return username.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || (v >= 0x30 && v <= 0x39) // 0-9
                || v == 0x2E // .
                || v == 0x5F // _
                || v == 0x2D // -
        }
    }

    /// Builds the narrow sudoers rule allowing only the three literal fan helper commands.
    static func sudoersRule(forUsername username: String) -> String? {
        guard isValidUsername(username) else { return nil }
        let allowedModes: [FanMode] = [.auto, .cool, .max]
        let commandList = allowedModes
            .map { "\(installedHelperPath) \($0.rawValue)" }
            .joined(separator: ", ")
        return "\(username) ALL=(root) NOPASSWD: \(commandList)"
    }

    /// Computes and compares SHA-256 digests of two files.
    static func filesHaveMatchingSHA256(_ firstPath: String, _ secondPath: String) -> Bool {
        guard
            let firstDigest = sha256Digest(ofFileAt: firstPath),
            let secondDigest = sha256Digest(ofFileAt: secondPath)
        else {
            return false
        }
        return firstDigest == secondDigest
    }

    private static func sha256Digest(ofFileAt path: String) -> SHA256.Digest? {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return nil
        }
        defer {
            try? handle.close()
        }

        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize()
    }

    /// Classifies whether a non-zero `sudo -n` exit indicates missing sudoers authorization
    /// rather than an SMC runtime error from the helper binary itself.
    static func isSudoPasswordRequiredError(exitStatus: Int32, stderr: String) -> Bool {
        guard exitStatus != 0 else { return false }
        let normalized = stderr.lowercased()
        let authIndicators = [
            "password is required",
            "a password is required",
            "not in the sudoers",
            "is not allowed to execute",
            "a terminal is required to read the password"
        ]
        return authIndicators.contains { normalized.contains($0) }
    }

    static func installAppleScriptArguments(
        bundledPath: String,
        username: String,
        mode: FanMode
    ) -> [String] {
        [
            "-e",
            installAppleScriptSource,
            "--",
            bundledPath,
            username,
            mode.rawValue
        ]
    }

    private func runViaSudo(mode: FanMode) async -> SudoExecutionResult {
        let outcome = await runSubprocess(
            executablePath: "/usr/bin/sudo",
            arguments: ["-n", Self.installedHelperPath, mode.rawValue]
        )

        switch outcome {
        case .failure(let error):
            return .failed(error)
        case .success(let output):
            if output.status == 0 {
                return .success
            }
            if Self.isSudoPasswordRequiredError(exitStatus: output.status, stderr: output.stderr) {
                return .passwordRequired
            }
            return .failed(.helperFailed(Self.conciseErrorMessage(from: output.stderr)))
        }
    }

    /// Installs the helper and validated sudoers rule via a single administrator prompt,
    /// then immediately executes the helper with the requested fan mode.
    private func installHelperAndRun(bundledPath: String, mode: FanMode) async -> Result<Void, FanControlError> {
        let username = NSUserName()
        guard Self.sudoersRule(forUsername: username) != nil else {
            return .failure(.helperFailed("Invalid macOS username for fan helper setup."))
        }

        let outcome = await runSubprocess(
            executablePath: "/usr/bin/osascript",
            arguments: Self.installAppleScriptArguments(
                bundledPath: bundledPath,
                username: username,
                mode: mode
            )
        )

        switch outcome {
        case .failure(let error):
            return .failure(error)
        case .success(let output):
            if output.status == 0 {
                return .success(())
            }
            if output.stderr.contains("-128") || output.stderr.localizedCaseInsensitiveContains("User canceled") {
                return .failure(.userCanceled)
            }
            return .failure(.helperFailed(Self.conciseErrorMessage(from: output.stderr)))
        }
    }

    private func runSubprocess(
        executablePath: String,
        arguments: [String]
    ) async -> Result<SubprocessOutput, FanControlError> {
        let state = SubprocessState()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || state.isCancelled {
                    state.resumeOnce(continuation, with: .failure(.userCanceled))
                    return
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let group = DispatchGroup()
                group.enter()
                process.terminationHandler = { terminated in
                    state.setTerminationStatus(terminated.terminationStatus)
                    group.leave()
                }

                if Task.isCancelled || state.isCancelled {
                    process.terminationHandler = nil
                    group.leave()
                    state.resumeOnce(continuation, with: .failure(.userCanceled))
                    return
                }

                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    group.leave()
                    state.resumeOnce(continuation, with: .failure(.helperFailed(error.localizedDescription)))
                    return
                }

                if state.markStarted(process) && process.isRunning {
                    process.terminate()
                }

                // Drain stdout and stderr concurrently to prevent pipe buffer deadlocks.
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    _ = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    state.setStderrData(data)
                    group.leave()
                }

                group.notify(queue: .global(qos: .userInitiated)) {
                    let snapshot = state.snapshotCompletion()
                    if snapshot.cancelled {
                        state.resumeOnce(continuation, with: .failure(.userCanceled))
                        return
                    }

                    let stderrText = String(decoding: snapshot.stderrData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    state.resumeOnce(
                        continuation,
                        with: .success(SubprocessOutput(status: snapshot.status, stderr: stderrText))
                    )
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
