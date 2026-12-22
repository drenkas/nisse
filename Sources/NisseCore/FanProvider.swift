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

        // 3. SwiftPM build outputs relative to current working directory.
        let cwd = fm.currentDirectoryPath
        candidates.append(cwd + "/.build/release/NisseFanHelper")
        candidates.append(cwd + "/.build/debug/NisseFanHelper")

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// Applies the requested fan mode asynchronously using `osascript` privilege escalation.
    public func setMode(_ mode: FanMode) async -> Result<Void, FanControlError> {
        guard let helperPath = locateHelperPath() else {
            return .failure(.helperNotFound)
        }

        let escapedShellPath = Self.shellSingleQuoteEscape(helperPath)
        let shellCommand = "\(escapedShellPath) \(mode.rawValue)"
        let appleScriptCommand = "do shell script \"\(Self.appleScriptStringEscape(shellCommand))\" with administrator privileges"

        let result = await runOSAScript(script: appleScriptCommand)
        if case .success = result {
            lock.withLock {
                requestedManualMode = (mode == .auto) ? nil : mode
            }
        }
        return result
    }

    private func runOSAScript(script: String) async -> Result<Void, FanControlError> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    continuation.resume(returning: .failure(.helperFailed(error.localizedDescription)))
                    return
                }

                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrText = String(decoding: stderrData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                if process.terminationStatus == 0 {
                    continuation.resume(returning: .success(()))
                    return
                }

                if stderrText.contains("-128") || stderrText.localizedCaseInsensitiveContains("User canceled") {
                    continuation.resume(returning: .failure(.userCanceled))
                    return
                }

                let conciseError = Self.conciseErrorMessage(from: stderrText)
                continuation.resume(returning: .failure(.helperFailed(conciseError)))
            }
        }
    }

    static func shellSingleQuoteEscape(_ path: String) -> String {
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    static func appleScriptStringEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func conciseErrorMessage(from stderr: String) -> String {
        guard !stderr.isEmpty else {
            return "Fan helper exited with an error."
        }
        let firstLine = stderr.split(whereSeparator: \.isNewline).first.map(String.init) ?? stderr
        return String(firstLine.prefix(140))
    }
}
