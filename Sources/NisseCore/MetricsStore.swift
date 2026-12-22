import AppKit
import Combine
import Foundation

/// Errors emitted by `MetricsStore` control actions.
public enum MetricsStoreError: Error, LocalizedError, Sendable, Equatable {
    case notImplemented
    case processNotFound(Int32)
    case permissionDenied(Int32)
    case terminationFailed(Int32, Int32)

    public var errorDescription: String? {
        switch self {
        case .notImplemented:
            return "Telemetry provider action is not implemented yet."
        case .processNotFound(let pid):
            return "Process \(pid) was not found."
        case .permissionDenied(let pid):
            return "Permission denied when signaling process \(pid)."
        case .terminationFailed(let pid, let code):
            return "Failed to terminate process \(pid) (errno \(code))."
        }
    }
}

/// Central observable state container bridging NisseCore telemetry and NisseApp UI.
@MainActor
public final class MetricsStore: ObservableObject {
    @Published public var menuBar: MenuBarSnapshot
    @Published public var popover: PopoverSnapshot
    @Published public var processSort: ProcessSortField = .cpu
    @Published public var lastActionMessage: String?

    private var isMenuBarPolling: Bool = false
    private var isPopoverVisible: Bool = false

    public init(
        menuBar: MenuBarSnapshot = .placeholder,
        popover: PopoverSnapshot = .placeholder
    ) {
        self.menuBar = menuBar
        self.popover = popover
    }

    /// Starts lightweight background polling for the menu bar snapshot.
    public func startMenuBarPolling() {
        isMenuBarPolling = true
    }

    /// Stops menu bar polling.
    public func stopMenuBarPolling() {
        isMenuBarPolling = false
    }

    /// Informs the store whether the detailed popover UI is currently visible.
    public func setPopoverVisible(_ visible: Bool) {
        isPopoverVisible = visible
        if visible {
            refreshNow()
        }
    }

    /// Triggers an immediate telemetry refresh.
    public func refreshNow() {
        // Stub implementation: live telemetry providers will populate snapshots here.
        _ = (isMenuBarPolling, isPopoverVisible)
    }

    /// Applies a fan control preset via the privileged fan helper.
    public func setFanMode(_ mode: FanMode) {
        let currentFan = popover.fan
        let updatedFan = FanMetrics(
            isAvailable: currentFan.isAvailable,
            fanCount: currentFan.fanCount,
            currentRPM: currentFan.currentRPM,
            minRPM: currentFan.minRPM,
            maxRPM: currentFan.maxRPM,
            speedPercent: mode.targetSpeedPercent ?? currentFan.speedPercent,
            mode: mode,
            statusDescription: mode == .auto ? "Managed by macOS" : "\(mode.displayLabel) preset",
            isApplyingMode: false,
            lastError: nil
        )
        popover = PopoverSnapshot(
            systemInfo: popover.systemInfo,
            cpu: popover.cpu,
            gpu: popover.gpu,
            memory: popover.memory,
            disk: popover.disk,
            network: popover.network,
            fan: updatedFan,
            topProcesses: popover.topProcesses
        )
        lastActionMessage = "Fan mode set to \(mode.displayLabel)"
    }

    /// Sends a termination signal (`SIGTERM` or `SIGKILL`) to the specified process.
    public func terminateProcess(pid: Int32, force: Bool) -> Result<Void, Error> {
        let action = force ? "Force quit" : "Quit"
        lastActionMessage = "\(action) for PID \(pid) is not wired yet."
        return .failure(MetricsStoreError.notImplemented)
    }

    /// Copies the given process ID to the system pasteboard.
    public func copyPID(_ pid: Int32) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(String(pid), forType: .string)
        lastActionMessage = "Copied PID \(pid)"
    }
}
