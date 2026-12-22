import AppKit
import Combine
import Foundation

/// Errors emitted by `MetricsStore` control actions.
public enum MetricsStoreError: Error, LocalizedError, Sendable, Equatable {
    case notImplemented
    case processNotFound(Int32)
    case permissionDenied(Int32)
    case terminationFailed(Int32, Int32)
    case cannotTerminateSelf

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
        case .cannotTerminateSelf:
            return "Cannot terminate Nisse itself."
        }
    }
}

/// Internal background coordinator that owns all telemetry providers and polling timers
/// on a dedicated serial utility queue so `@MainActor` remains completely responsive.
private final class TelemetryCoordinator: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.nisse.telemetry.sampling", qos: .utility)

    let smcClient: SMCClient
    let hidTempReader: HIDTempReader
    let cpuProvider: CPUProvider
    let gpuProvider: GPUProvider
    let memoryProvider: MemoryProvider
    let diskProvider: DiskProvider
    let networkProvider: NetworkProvider
    let fanProvider: FanProvider
    let processProvider: ProcessProvider
    let systemInfoProvider: SystemInfoProvider

    private var menuBarTimer: DispatchSourceTimer?
    private var popoverTimer: DispatchSourceTimer?

    init() {
        let smc = SMCClient()
        let hid = HIDTempReader()
        self.smcClient = smc
        self.hidTempReader = hid
        self.cpuProvider = CPUProvider(smcClient: smc, hidTempReader: hid)
        self.gpuProvider = GPUProvider(smcClient: smc, hidTempReader: hid)
        self.memoryProvider = MemoryProvider()
        self.diskProvider = DiskProvider()
        self.networkProvider = NetworkProvider()
        self.fanProvider = FanProvider(smcClient: smc)
        self.processProvider = ProcessProvider()
        self.systemInfoProvider = SystemInfoProvider()
    }

    deinit {
        stopAllTimersSync()
    }

    func sampleMenuBar() -> MenuBarSnapshot {
        let cpuSample = cpuProvider.sampleMenuBar()
        let memorySample = memoryProvider.sample()
        return MenuBarSnapshot(
            cpuUsagePercent: cpuSample.totalUsagePercent,
            cpuTempCelsius: cpuSample.temperatureCelsius,
            memoryUsagePercent: memorySample.usagePercent
        )
    }

    func samplePopover(
        processSort: ProcessSortField,
        includeProcesses: Bool,
        isApplyingFanMode: Bool,
        fanLastError: String?
    ) -> (popover: PopoverSnapshot, menuBar: MenuBarSnapshot, sampledProcesses: Bool, hasCPUDelta: Bool) {
        // Query SMC first and only fall back to IOHID when either CPU or GPU temperature is missing.
        let smcCPUTemp = smcClient.readCPUTemperature()
        let smcGPUTemp = smcClient.readGPUTemperature()
        let hidTemps: HIDTemperatureReading? = (smcCPUTemp == nil || smcGPUTemp == nil)
            ? hidTempReader.readTemperatures()
            : nil

        let cpu = cpuProvider.sample(resolvedTemperature: smcCPUTemp ?? hidTemps?.cpuCelsius)
        let gpu = gpuProvider.sample(resolvedTemperature: smcGPUTemp ?? hidTemps?.gpuCelsius)
        let memory = memoryProvider.sample()
        let disk = diskProvider.sample()
        let network = networkProvider.sample()
        let fan = fanProvider.sample(isApplyingMode: isApplyingFanMode, lastError: fanLastError)
        let processSample: (entries: [ProcessEntry], hasCPUDelta: Bool) = includeProcesses
            ? processProvider.sampleTopProcessesWithDeltaInfo(sortedBy: processSort, limit: 6)
            : ([], false)
        let systemInfo = systemInfoProvider.sample(gpuCoreCount: gpu.coreCount)

        let popover = PopoverSnapshot(
            systemInfo: systemInfo,
            cpu: cpu,
            gpu: gpu,
            memory: memory,
            disk: disk,
            network: network,
            fan: fan,
            topProcesses: processSample.entries
        )
        let menuBar = MenuBarSnapshot(
            cpuUsagePercent: cpu.totalUsagePercent,
            cpuTempCelsius: cpu.temperatureCelsius,
            memoryUsagePercent: memory.usagePercent
        )
        return (popover, menuBar, includeProcesses, processSample.hasCPUDelta)
    }

    func startMenuBarTimer(interval: TimeInterval = 2.0, handler: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.menuBarTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(150))
            timer.setEventHandler(handler: handler)
            self.menuBarTimer = timer
            timer.resume()
        }
    }

    func stopMenuBarTimer() {
        queue.async { [weak self] in
            self?.menuBarTimer?.cancel()
            self?.menuBarTimer = nil
        }
    }

    func startPopoverTimer(interval: TimeInterval = 1.0, handler: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.popoverTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            // Delay the first timer tick by `interval` because `setPopoverVisible(true)` triggers an immediate sample.
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
            timer.setEventHandler(handler: handler)
            self.popoverTimer = timer
            timer.resume()
        }
    }

    func stopPopoverTimer() {
        queue.async { [weak self] in
            self?.popoverTimer?.cancel()
            self?.popoverTimer = nil
        }
    }

    private func stopAllTimersSync() {
        menuBarTimer?.cancel()
        menuBarTimer = nil
        popoverTimer?.cancel()
        popoverTimer = nil
    }
}

/// Central observable state container bridging NisseCore telemetry and NisseApp UI.
@MainActor
public final class MetricsStore: ObservableObject {
    @Published public var menuBar: MenuBarSnapshot
    @Published public var popover: PopoverSnapshot
    @Published public var processSort: ProcessSortField = .cpu {
        didSet {
            guard oldValue != processSort else { return }
            reSortCurrentProcesses()
            if isPopoverVisible {
                sampleProcessesOnlyAsync()
            }
        }
    }
    @Published public var lastActionMessage: String?
    @Published public private(set) var isProcessesPaused: Bool = false

    /// Minimum interval between periodic Top Processes refreshes while the popover is open.
    public let processRefreshInterval: TimeInterval

    private let coordinator = TelemetryCoordinator()
    private var isMenuBarPolling: Bool = false
    private var isPopoverVisible: Bool = false
    private var isApplyingFanMode: Bool = false
    private var applyingFanMode: FanMode?
    private var fanLastError: String?
    private var fanModeTask: Task<Void, Never>?
    private var postTerminateRefreshTask: Task<Void, Never>?
    private var lastProcessSampleUptime: TimeInterval?
    private(set) var popoverSampleCountForTesting: Int = 0
    private(set) var processSampleCountForTesting: Int = 0

    public init(
        menuBar: MenuBarSnapshot = .placeholder,
        popover: PopoverSnapshot = .placeholder,
        processRefreshInterval: TimeInterval = 4.0
    ) {
        self.menuBar = menuBar
        self.popover = popover
        self.processRefreshInterval = processRefreshInterval
    }

    deinit {
        fanModeTask?.cancel()
        postTerminateRefreshTask?.cancel()
    }

    /// Starts lightweight background polling for the menu bar snapshot (2.0s interval).
    public func startMenuBarPolling() {
        guard !isMenuBarPolling else { return }
        isMenuBarPolling = true

        coordinator.startMenuBarTimer(interval: 2.0) { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isMenuBarPolling, !self.isPopoverVisible else { return }
                self.sampleMenuBarAsync()
            }
        }
    }

    /// Stops menu bar polling.
    public func stopMenuBarPolling() {
        isMenuBarPolling = false
        coordinator.stopMenuBarTimer()
    }

    /// Informs the store whether the detailed popover UI is currently visible.
    public func setPopoverVisible(_ visible: Bool) {
        let wasVisible = isPopoverVisible
        isPopoverVisible = visible

        if visible {
            if !wasVisible {
                coordinator.startPopoverTimer(interval: 1.0) { [weak self] in
                    guard let self else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.isPopoverVisible else { return }
                        self.samplePopoverAsync(forceProcessRefresh: false)
                    }
                }
            }
            refreshNow()
        } else {
            coordinator.stopPopoverTimer()
            postTerminateRefreshTask?.cancel()
            postTerminateRefreshTask = nil
            coordinator.processProvider.resetBaseline()
            lastProcessSampleUptime = nil
            isProcessesPaused = false
            fanLastError = nil
            if popover.fan.lastError != nil {
                updateFanMetrics { current in
                    FanMetrics(
                        isAvailable: current.isAvailable,
                        fanCount: current.fanCount,
                        currentRPM: current.currentRPM,
                        minRPM: current.minRPM,
                        maxRPM: current.maxRPM,
                        speedPercent: current.speedPercent,
                        mode: current.mode,
                        statusDescription: current.statusDescription,
                        isApplyingMode: current.isApplyingMode,
                        lastError: nil
                    )
                }
            }
        }
    }

    /// Triggers an immediate telemetry refresh appropriate for the current visibility state.
    public func refreshNow() {
        if isPopoverVisible {
            samplePopoverAsync(forceProcessRefresh: true)
        } else {
            sampleMenuBarAsync()
        }
    }

    /// Pauses or resumes periodic Top Processes refreshes (e.g., while hovering over the list).
    public func setProcessesPaused(_ paused: Bool) {
        isProcessesPaused = paused
    }

    /// Applies a fan control preset via the privileged fan helper.
    public func setFanMode(_ mode: FanMode) {
        fanModeTask?.cancel()
        isApplyingFanMode = true
        applyingFanMode = mode
        fanLastError = nil

        updateFanMetrics { current in
            FanMetrics(
                isAvailable: current.isAvailable,
                fanCount: current.fanCount,
                currentRPM: current.currentRPM,
                minRPM: current.minRPM,
                maxRPM: current.maxRPM,
                speedPercent: current.speedPercent,
                mode: mode,
                statusDescription: "Applying \(mode.displayLabel)...",
                isApplyingMode: true,
                lastError: nil
            )
        }

        let fanProvider = coordinator.fanProvider
        fanModeTask = Task { [weak self] in
            let result = await fanProvider.setMode(mode)
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isApplyingFanMode = false
                self.applyingFanMode = nil

                switch result {
                case .success:
                    self.fanLastError = nil
                    self.lastActionMessage = "Fan mode set to \(mode.displayLabel)"
                    self.samplePopoverAsync()

                case .failure(let error):
                    let message = error.localizedDescription
                    self.fanLastError = message
                    self.lastActionMessage = message
                    self.updateFanMetrics { current in
                        FanMetrics(
                            isAvailable: current.isAvailable,
                            fanCount: current.fanCount,
                            currentRPM: current.currentRPM,
                            minRPM: current.minRPM,
                            maxRPM: current.maxRPM,
                            speedPercent: current.speedPercent,
                            mode: current.mode,
                            statusDescription: current.statusDescription,
                            isApplyingMode: false,
                            lastError: message
                        )
                    }
                    // Refresh live SMC state immediately so optimistic mode/status reverts cleanly.
                    self.samplePopoverAsync()
                }
            }
        }
    }

    /// Sends a termination signal (`SIGTERM` or `SIGKILL`) to the specified process.
    public func terminateProcess(pid: Int32, force: Bool) -> Result<Void, Error> {
        let result = coordinator.processProvider.terminateProcess(pid: pid, force: force)
        let action = force ? "Force quit" : "Quit"

        switch result {
        case .success:
            lastActionMessage = "\(action) signal sent to PID \(pid)"
            if isPopoverVisible {
                samplePopoverAsync(forceProcessRefresh: true)
                schedulePostTerminateRefresh()
            }
        case .failure(let error):
            lastActionMessage = error.localizedDescription
        }
        return result
    }

    /// Sends a termination signal to a single or grouped process entry.
    public func terminateProcess(_ entry: ProcessEntry, force: Bool) -> Result<Void, Error> {
        let result = coordinator.processProvider.terminateProcessGroup(
            pids: entry.memberPIDs,
            primaryPID: entry.pid,
            force: force
        )
        let action = force ? "Force quit" : "Quit"

        switch result {
        case .success:
            if entry.processCount > 1 {
                lastActionMessage = "\(action) signal sent to \(entry.name) (\(entry.processCount) processes)"
            } else {
                lastActionMessage = "\(action) signal sent to \(entry.name) (PID \(entry.pid))"
            }
            if isPopoverVisible {
                samplePopoverAsync(forceProcessRefresh: true)
                schedulePostTerminateRefresh()
            }
        case .failure(let error):
            lastActionMessage = error.localizedDescription
        }
        return result
    }

    /// Copies the given process ID to the system pasteboard.
    public func copyPID(_ pid: Int32) {
        coordinator.processProvider.copyPID(pid)
        lastActionMessage = "Copied PID \(pid)"
    }

    // MARK: - Private Sampling Helpers

    private func sampleMenuBarAsync() {
        let coordinator = self.coordinator
        coordinator.queue.async { [weak self] in
            let snapshot = coordinator.sampleMenuBar()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.menuBar = snapshot
            }
        }
    }

    private func samplePopoverAsync(forceProcessRefresh: Bool = false) {
        let coordinator = self.coordinator
        let sortField = self.processSort
        let applying = self.isApplyingFanMode
        let errorMsg = self.fanLastError

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let effectiveRefreshInterval = max(0.0, processRefreshInterval - 0.1)
        let shouldSampleProcesses: Bool
        if forceProcessRefresh {
            shouldSampleProcesses = true
        } else if isProcessesPaused {
            shouldSampleProcesses = false
        } else if let lastUptime = lastProcessSampleUptime {
            shouldSampleProcesses = (nowUptime - lastUptime) >= effectiveRefreshInterval
        } else {
            shouldSampleProcesses = true
        }

        coordinator.queue.async { [weak self] in
            let result = coordinator.samplePopover(
                processSort: sortField,
                includeProcesses: shouldSampleProcesses,
                isApplyingFanMode: applying,
                fanLastError: errorMsg
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.popoverSampleCountForTesting += 1
                if result.sampledProcesses {
                    self.processSampleCountForTesting += 1
                    if self.isPopoverVisible {
                        // Only apply the cooldown after a sample with a valid CPU delta baseline
                        // so warm-up samples refresh again on the very next 1.0s tick.
                        self.lastProcessSampleUptime = result.hasCPUDelta ? nowUptime : nil
                    }
                }

                let resolvedFan: FanMetrics
                if self.isApplyingFanMode, let targetMode = self.applyingFanMode {
                    // Preserve optimistic applying state while the privileged helper is still running.
                    let liveFan = result.popover.fan
                    resolvedFan = FanMetrics(
                        isAvailable: liveFan.isAvailable,
                        fanCount: liveFan.fanCount,
                        currentRPM: liveFan.currentRPM,
                        minRPM: liveFan.minRPM,
                        maxRPM: liveFan.maxRPM,
                        speedPercent: liveFan.speedPercent,
                        mode: targetMode,
                        statusDescription: "Applying \(targetMode.displayLabel)...",
                        isApplyingMode: true,
                        lastError: nil
                    )
                } else {
                    let liveFan = result.popover.fan
                    resolvedFan = FanMetrics(
                        isAvailable: liveFan.isAvailable,
                        fanCount: liveFan.fanCount,
                        currentRPM: liveFan.currentRPM,
                        minRPM: liveFan.minRPM,
                        maxRPM: liveFan.maxRPM,
                        speedPercent: liveFan.speedPercent,
                        mode: liveFan.mode,
                        statusDescription: liveFan.statusDescription,
                        isApplyingMode: false,
                        lastError: self.fanLastError
                    )
                }

                let resolvedProcesses: [ProcessEntry]
                if !result.sampledProcesses || (!forceProcessRefresh && self.isProcessesPaused) {
                    // Keep the existing Top Processes list frozen while throttled or paused on hover.
                    resolvedProcesses = self.popover.topProcesses
                } else if sortField == self.processSort {
                    resolvedProcesses = result.popover.topProcesses
                } else {
                    // Avoid overwriting a newer sort selection with an out-of-order async sample.
                    resolvedProcesses = ProcessProvider.sort(self.popover.topProcesses, by: self.processSort)
                }

                self.popover = PopoverSnapshot(
                    systemInfo: result.popover.systemInfo,
                    cpu: result.popover.cpu,
                    gpu: result.popover.gpu,
                    memory: result.popover.memory,
                    disk: result.popover.disk,
                    network: result.popover.network,
                    fan: resolvedFan,
                    topProcesses: resolvedProcesses
                )
                self.menuBar = result.menuBar
            }
        }
    }

    private func sampleProcessesOnlyAsync() {
        let coordinator = self.coordinator
        let sortField = self.processSort
        let nowUptime = ProcessInfo.processInfo.systemUptime

        coordinator.queue.async { [weak self] in
            let sample = coordinator.processProvider.sampleTopProcessesWithDeltaInfo(sortedBy: sortField, limit: 6)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isPopoverVisible {
                    self.lastProcessSampleUptime = sample.hasCPUDelta ? nowUptime : nil
                }
                guard sortField == self.processSort else { return }
                self.processSampleCountForTesting += 1
                self.popover = PopoverSnapshot(
                    systemInfo: self.popover.systemInfo,
                    cpu: self.popover.cpu,
                    gpu: self.popover.gpu,
                    memory: self.popover.memory,
                    disk: self.popover.disk,
                    network: self.popover.network,
                    fan: self.popover.fan,
                    topProcesses: sample.entries
                )
            }
        }
    }

    private func schedulePostTerminateRefresh() {
        postTerminateRefreshTask?.cancel()
        postTerminateRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self, self.isPopoverVisible else { return }
            self.samplePopoverAsync(forceProcessRefresh: true)
        }
    }

    private func reSortCurrentProcesses() {
        let sorted = ProcessProvider.sort(popover.topProcesses, by: processSort)
        popover = PopoverSnapshot(
            systemInfo: popover.systemInfo,
            cpu: popover.cpu,
            gpu: popover.gpu,
            memory: popover.memory,
            disk: popover.disk,
            network: popover.network,
            fan: popover.fan,
            topProcesses: sorted
        )
    }

    private func updateFanMetrics(_ transform: (FanMetrics) -> FanMetrics) {
        popover = PopoverSnapshot(
            systemInfo: popover.systemInfo,
            cpu: popover.cpu,
            gpu: popover.gpu,
            memory: popover.memory,
            disk: popover.disk,
            network: popover.network,
            fan: transform(popover.fan),
            topProcesses: popover.topProcesses
        )
    }
}
