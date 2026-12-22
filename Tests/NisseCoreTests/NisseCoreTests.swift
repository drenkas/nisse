import XCTest
@testable import NisseCore

final class NisseCoreTests: XCTestCase {
    // MARK: - Model Contract Tests

    func testSnapshotsPlaceholderAndPreview() {
        XCTAssertEqual(MenuBarSnapshot.placeholder.cpuUsagePercent, 0)
        XCTAssertNil(MenuBarSnapshot.placeholder.cpuTempCelsius)
        XCTAssertGreaterThan(MenuBarSnapshot.preview.cpuUsagePercent, 0)

        XCTAssertEqual(PopoverSnapshot.placeholder.topProcesses.count, 0)
        XCTAssertFalse(PopoverSnapshot.preview.topProcesses.isEmpty)
        XCTAssertEqual(PopoverSnapshot.preview.fan.mode, .auto)
    }

    func testEnumDisplayLabelsAndMapping() {
        XCTAssertEqual(LoadStatus.from(usagePercent: 5), .idle)
        XCTAssertEqual(LoadStatus.from(usagePercent: 30), .normal)
        XCTAssertEqual(LoadStatus.from(usagePercent: 65), .busy)
        XCTAssertEqual(LoadStatus.from(usagePercent: 95), .heavy)
        XCTAssertEqual(LoadStatus.heavy.displayLabel, "Heavy")

        XCTAssertEqual(MemoryPressure.normal.displayLabel, "Normal")
        XCTAssertEqual(MemoryPressure.warning.displayLabel, "Warning")
        XCTAssertEqual(MemoryPressure.critical.displayLabel, "Critical")

        XCTAssertNil(FanMode.auto.targetSpeedPercent)
        XCTAssertEqual(FanMode.cool.targetSpeedPercent, 70.0)
        XCTAssertEqual(FanMode.max.targetSpeedPercent, 100.0)

        XCTAssertEqual(ProcessSortField.cpu.displayLabel, "CPU")
        XCTAssertEqual(ProcessSortField.memory.displayLabel, "Memory")
    }

    func testProcessEntryIdentity() {
        let entry = ProcessEntry(
            pid: 1234,
            name: "Nisse",
            memoryBytes: 1024,
            cpuPercent: 1.5,
            isOwnUser: true
        )
        XCTAssertEqual(entry.id, 1234)
        XCTAssertEqual(entry.pid, 1234)
    }

    // MARK: - SMC Encoding & Decoding Tests

    func testSMCKeyDataStructSizeMatchesKernelABI() {
        XCTAssertEqual(MemoryLayout<SMCKeyData>.size, 80)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.stride, 80)

        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.key), 0)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.vers), 4)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.pLimitData), 12)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.keyInfo), 28)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.result), 40)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.status), 41)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.data8), 42)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.data32), 44)
        XCTAssertEqual(MemoryLayout<SMCKeyData>.offset(of: \.bytes), 48)
    }

    func testSMCClampedIntHandlesMalformedFloats() {
        XCTAssertEqual(SMCClient.clampedInt(nil, min: 0, max: 100), 0)
        XCTAssertEqual(SMCClient.clampedInt(.nan, min: 0, max: 100), 0)
        XCTAssertEqual(SMCClient.clampedInt(.infinity, min: 0, max: 100), 0)
        XCTAssertEqual(SMCClient.clampedInt(-.infinity, min: 0, max: 100), 0)
        XCTAssertEqual(SMCClient.clampedInt(1e30, min: 0, max: 100_000), 100_000)
        XCTAssertEqual(SMCClient.clampedInt(-500.0, min: 0, max: 100_000), 0)
        XCTAssertEqual(SMCClient.clampedInt(2499.6, min: 0, max: 100_000), 2500)
    }

    func testSMCFourCCEncodingAndDecoding() {
        let keys = ["Tp09", "flt ", "sp78", "fpe2", "ui8 ", "F0Ac", "FNum"]
        for key in keys {
            let encoded = SMCClient.encodeFourCC(key)
            XCTAssertEqual(SMCClient.decodeFourCC(encoded), key)
        }
        // Verify big-endian packing for "FNum" (0x46, 0x4E, 0x75, 0x6D).
        XCTAssertEqual(SMCClient.encodeFourCC("FNum"), 0x464E756D)
    }

    func testSMCDataTypeDecodingAndEncoding() throws {
        // Little-endian IEEE 754 float (`flt `) used by Apple Silicon SMC.
        let fltBytes = try XCTUnwrap(SMCClient.encodeValue(54.25, dataType: "flt ", dataSize: 4))
        XCTAssertEqual(fltBytes.count, 4)
        let decodedFlt = try XCTUnwrap(SMCClient.decodeValue(bytes: fltBytes, dataSize: 4, dataType: "flt "))
        XCTAssertEqual(decodedFlt, 54.25, accuracy: 0.001)

        // Signed 7.8 fixed-point (`sp78`) positive and negative.
        let sp78Pos = try XCTUnwrap(SMCClient.encodeValue(63.5, dataType: "sp78", dataSize: 2))
        XCTAssertEqual(sp78Pos, [0x3F, 0x80])
        XCTAssertEqual(try XCTUnwrap(SMCClient.decodeValue(bytes: sp78Pos, dataSize: 2, dataType: "sp78")), 63.5, accuracy: 0.01)

        let sp78Neg = try XCTUnwrap(SMCClient.encodeValue(-12.25, dataType: "sp78", dataSize: 2))
        XCTAssertEqual(try XCTUnwrap(SMCClient.decodeValue(bytes: sp78Neg, dataSize: 2, dataType: "sp78")), -12.25, accuracy: 0.01)

        // Unsigned 14.2 fixed-point (`fpe2`) used for fan RPM on Intel SMC.
        let fpe2Bytes = try XCTUnwrap(SMCClient.encodeValue(2400.25, dataType: "fpe2", dataSize: 2))
        XCTAssertEqual(try XCTUnwrap(SMCClient.decodeValue(bytes: fpe2Bytes, dataSize: 2, dataType: "fpe2")), 2400.25, accuracy: 0.01)

        // Unsigned integer types (`ui8 `, `ui16`, `ui32`).
        XCTAssertEqual(SMCClient.decodeValue(bytes: [0x02], dataSize: 1, dataType: "ui8 "), 2.0)
        XCTAssertEqual(SMCClient.encodeValue(1.0, dataType: "ui8 ", dataSize: 1), [0x01])

        XCTAssertEqual(SMCClient.decodeValue(bytes: [0x16, 0xA8], dataSize: 2, dataType: "ui16"), 5800.0)
        XCTAssertEqual(SMCClient.decodeValue(bytes: [0x00, 0x01, 0x86, 0xA0], dataSize: 4, dataType: "ui32"), 100_000.0)
    }

    // MARK: - RingBuffer & Helper Unit Tests

    func testRingBufferCapacityAndFIFOEviction() {
        var buffer = RingBuffer<Int>(capacity: 3)
        XCTAssertTrue(buffer.isEmpty)

        buffer.append(1)
        buffer.append(2)
        buffer.append(3)
        XCTAssertEqual(buffer.elements, [1, 2, 3])
        XCTAssertEqual(buffer.count, 3)

        buffer.append(4)
        buffer.append(5)
        XCTAssertEqual(buffer.elements, [3, 4, 5])
        XCTAssertEqual(buffer.count, 3)

        buffer.removeAll()
        XCTAssertTrue(buffer.isEmpty)
    }

    func testUptimeFormatting() {
        XCTAssertEqual(SystemInfoProvider.formatUptime(seconds: 0), "up 0 mins")
        XCTAssertEqual(SystemInfoProvider.formatUptime(seconds: 60), "up 1 min")
        XCTAssertEqual(SystemInfoProvider.formatUptime(seconds: 4 * 3600 + 12 * 60), "up 4 hrs, 12 mins")
        XCTAssertEqual(SystemInfoProvider.formatUptime(seconds: 1 * 3600 + 1 * 60), "up 1 hr, 1 min")
        XCTAssertEqual(SystemInfoProvider.formatUptime(seconds: 1 * 86400 + 21 * 3600), "up 1 day, 21 hrs")
        XCTAssertEqual(SystemInfoProvider.formatUptime(seconds: 3 * 86400 + 1 * 3600), "up 3 days, 1 hr")
    }

    func testHIDSensorClassification() {
        XCTAssertEqual(HIDTempReader.classifySensor("PMU tdie1"), .cpu)
        XCTAssertEqual(HIDTempReader.classifySensor("pACC MTR Temp Sensor0"), .cpu)
        XCTAssertEqual(HIDTempReader.classifySensor("eACC MTR Temp Sensor1"), .cpu)
        XCTAssertEqual(HIDTempReader.classifySensor("SOC MTR Temp Sensor0"), .cpu)

        XCTAssertEqual(HIDTempReader.classifySensor("GPU MTR Temp Sensor1"), .gpu)
        XCTAssertEqual(HIDTempReader.classifySensor("PMU2 tdie3"), .gpu)
        XCTAssertEqual(HIDTempReader.classifySensor("gACC MTR Temp"), .gpu)

        XCTAssertEqual(HIDTempReader.classifySensor("NAND CH0 temp"), .other)
    }

    func testFanHelperInstallAppleScriptArguments() {
        let helperPath = "/Applications/Nisse's \"App\"\n/Contents/Helpers/nisse-fan-helper"
        let args = FanProvider.installAppleScriptArguments(
            bundledPath: helperPath,
            username: "dmytrorenkas",
            mode: .cool
        )
        XCTAssertEqual(args.count, 6)
        XCTAssertEqual(args[0], "-e")
        XCTAssertTrue(args[1].contains("on run argv"))
        XCTAssertTrue(args[1].contains("quoted form of (item 1 of argv)"))
        XCTAssertTrue(args[1].contains("quoted form of (item 2 of argv)"))
        XCTAssertTrue(args[1].contains("quoted form of (item 3 of argv)"))
        XCTAssertTrue(args[1].contains("/usr/sbin/visudo -cf"))
        XCTAssertTrue(args[1].contains(FanProvider.installedHelperPath))
        XCTAssertTrue(args[1].contains(FanProvider.sudoersFilePath))
        XCTAssertEqual(args[2], "--")
        XCTAssertEqual(args[3], helperPath)
        XCTAssertEqual(args[4], "dmytrorenkas")
        XCTAssertEqual(args[5], "cool")
    }

    func testFanHelperUsernameValidation() {
        XCTAssertTrue(FanProvider.isValidUsername("dmytrorenkas"))
        XCTAssertTrue(FanProvider.isValidUsername("john.doe_1"))
        XCTAssertTrue(FanProvider.isValidUsername("user-name.09_A"))

        XCTAssertFalse(FanProvider.isValidUsername(""))
        XCTAssertFalse(FanProvider.isValidUsername("john doe"))
        XCTAssertFalse(FanProvider.isValidUsername("john\ndoe"))
        XCTAssertFalse(FanProvider.isValidUsername("john\n"))
        XCTAssertFalse(FanProvider.isValidUsername("john'doe"))
        XCTAssertFalse(FanProvider.isValidUsername("john\"doe"))
        XCTAssertFalse(FanProvider.isValidUsername("root;rm -rf /"))
        XCTAssertFalse(FanProvider.isValidUsername("user$name"))
    }

    func testFanHelperSudoersRuleFormat() {
        let expected =
            "dmytrorenkas ALL=(root) NOPASSWD: " +
            "/Library/PrivilegedHelperTools/com.nisse.fan-helper auto, " +
            "/Library/PrivilegedHelperTools/com.nisse.fan-helper cool, " +
            "/Library/PrivilegedHelperTools/com.nisse.fan-helper max"

        XCTAssertEqual(FanProvider.sudoersRule(forUsername: "dmytrorenkas"), expected)
        XCTAssertFalse(expected.contains("*"))
        XCTAssertNil(FanProvider.sudoersRule(forUsername: "bad user"))
        XCTAssertNil(FanProvider.sudoersRule(forUsername: ""))
    }

    func testFanHelperSHA256Comparison() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("nisse-sha256-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("a.bin")
        let fileB = tempDir.appendingPathComponent("b.bin")
        let fileC = tempDir.appendingPathComponent("c.bin")
        let missing = tempDir.appendingPathComponent("missing.bin")

        try Data("helper-binary-v1".utf8).write(to: fileA)
        try Data("helper-binary-v1".utf8).write(to: fileB)
        try Data("helper-binary-v2".utf8).write(to: fileC)

        XCTAssertTrue(FanProvider.filesHaveMatchingSHA256(fileA.path, fileB.path))
        XCTAssertFalse(FanProvider.filesHaveMatchingSHA256(fileA.path, fileC.path))
        XCTAssertFalse(FanProvider.filesHaveMatchingSHA256(fileA.path, missing.path))
    }

    func testFanHelperSudoPasswordRequiredErrorClassification() {
        XCTAssertTrue(
            FanProvider.isSudoPasswordRequiredError(
                exitStatus: 1,
                stderr: "sudo: a password is required"
            )
        )
        XCTAssertTrue(
            FanProvider.isSudoPasswordRequiredError(
                exitStatus: 1,
                stderr: "sudo: password is required"
            )
        )
        XCTAssertTrue(
            FanProvider.isSudoPasswordRequiredError(
                exitStatus: 1,
                stderr: "dmytrorenkas is not in the sudoers file. This incident will be reported."
            )
        )
        XCTAssertTrue(
            FanProvider.isSudoPasswordRequiredError(
                exitStatus: 1,
                stderr: "Sorry, user dmytrorenkas is not allowed to execute '/Library/PrivilegedHelperTools/com.nisse.fan-helper cool' as root."
            )
        )

        // SMC runtime failures from the helper must not be misclassified as sudo auth errors.
        XCTAssertFalse(
            FanProvider.isSudoPasswordRequiredError(
                exitStatus: 1,
                stderr: "Failed to open AppleSMC connection."
            )
        )
        XCTAssertFalse(
            FanProvider.isSudoPasswordRequiredError(
                exitStatus: 2,
                stderr: "Failed to write SMC key F0Md."
            )
        )
        XCTAssertFalse(
            FanProvider.isSudoPasswordRequiredError(
                exitStatus: 0,
                stderr: "sudo: a password is required"
            )
        )
    }

    func testNetworkCounterDeltaAndWraparound() {
        // 64-bit monotonic increase and reset guard.
        XCTAssertEqual(NetworkProvider.byteDelta(current: 1_500, previous: 1_000, is64Bit: true), 500)
        XCTAssertEqual(NetworkProvider.byteDelta(current: 500, previous: 1_000, is64Bit: true), 0)

        // 32-bit wraparound across UInt32.max boundary.
        let prev = UInt64(UInt32.max) - 99
        let curr: UInt64 = 50
        XCTAssertEqual(NetworkProvider.byteDelta(current: curr, previous: prev, is64Bit: false), 150)
    }

    func testProcessProviderListsMoreThanFiftyProcessesOnLiveMacOS() {
        let provider = ProcessProvider()
        let pids = provider.listAllPIDs()
        // Catches any regression dividing `proc_listallpids` PID count by `MemoryLayout<pid_t>.stride`.
        XCTAssertGreaterThan(pids.count, 50)
    }

    func testProcessProviderRejectsSelfTermination() {
        let provider = ProcessProvider()
        let selfPID = getpid()

        let softResult = provider.terminateProcess(pid: selfPID, force: false)
        if case .failure(let error) = softResult {
            XCTAssertEqual(error as? MetricsStoreError, .cannotTerminateSelf)
        } else {
            XCTFail("Expected cannotTerminateSelf when attempting to terminate own PID")
        }

        let forceResult = provider.terminateProcess(pid: selfPID, force: true)
        if case .failure(let error) = forceResult {
            XCTAssertEqual(error as? MetricsStoreError, .cannotTerminateSelf)
        } else {
            XCTFail("Expected cannotTerminateSelf when attempting to force-terminate own PID")
        }
    }

    // MARK: - Live Non-Root Smoke Tests

    func testLiveTelemetryProvidersSmoke() {
        let smc = SMCClient()
        let hid = HIDTempReader()

        let cpuProvider = CPUProvider(smcClient: smc, hidTempReader: hid)
        let gpuProvider = GPUProvider(smcClient: smc, hidTempReader: hid)
        let memoryProvider = MemoryProvider()
        let diskProvider = DiskProvider()
        let networkProvider = NetworkProvider()
        let fanProvider = FanProvider(smcClient: smc)
        let systemInfoProvider = SystemInfoProvider()
        let processProvider = ProcessProvider()

        // Prime delta-based providers.
        _ = cpuProvider.sampleMenuBar()
        _ = diskProvider.sample()
        _ = networkProvider.sample()
        _ = processProvider.sampleTopProcesses(sortedBy: .cpu, limit: 6)

        Thread.sleep(forTimeInterval: 0.15)

        let cpu = cpuProvider.sample()
        let gpu = gpuProvider.sample()
        let memory = memoryProvider.sample()
        let disk = diskProvider.sample()
        let network = networkProvider.sample()
        let fan = fanProvider.sample()
        let sysInfo = systemInfoProvider.sample(gpuCoreCount: gpu.coreCount)
        let topByCPU = processProvider.sampleTopProcesses(sortedBy: .cpu, limit: 6)
        let topByMemory = processProvider.sampleTopProcesses(sortedBy: .memory, limit: 6)

        // CPU assertions
        XCTAssertGreaterThan(cpu.coreCount, 0)
        XCTAssertEqual(cpu.perCoreUsage.count, cpu.coreCount)
        XCTAssertGreaterThanOrEqual(cpu.totalUsagePercent, 0.0)
        XCTAssertLessThanOrEqual(cpu.totalUsagePercent, 100.0)
        if let cpuTemp = cpu.temperatureCelsius {
            XCTAssertGreaterThanOrEqual(cpuTemp, 15.0)
            XCTAssertLessThanOrEqual(cpuTemp, 125.0)
        }

        // GPU assertions
        XCTAssertGreaterThanOrEqual(gpu.utilizationPercent, 0.0)
        XCTAssertLessThanOrEqual(gpu.utilizationPercent, 100.0)
        XCTAssertEqual(gpu.history.count, 1)

        // Memory assertions
        XCTAssertGreaterThan(memory.totalBytes, 0)
        XCTAssertGreaterThan(memory.usedBytes, 0)
        XCTAssertLessThanOrEqual(memory.usedBytes, memory.totalBytes)
        XCTAssertGreaterThan(memory.usagePercent, 0.0)
        XCTAssertLessThanOrEqual(memory.usagePercent, 100.0)

        // Disk assertions
        XCTAssertGreaterThan(disk.totalBytes, 0)
        XCTAssertLessThanOrEqual(disk.freeBytes, disk.totalBytes)
        XCTAssertGreaterThanOrEqual(disk.usedPercent, 0.0)
        XCTAssertLessThanOrEqual(disk.usedPercent, 100.0)
        XCTAssertGreaterThanOrEqual(disk.readBytesPerSec, 0.0)
        XCTAssertGreaterThanOrEqual(disk.writeBytesPerSec, 0.0)

        // Network assertions
        XCTAssertFalse(network.interfaceName.isEmpty)
        XCTAssertFalse(network.displayName.isEmpty)
        XCTAssertGreaterThanOrEqual(network.downloadBytesPerSec, 0.0)
        XCTAssertGreaterThanOrEqual(network.uploadBytesPerSec, 0.0)
        XCTAssertEqual(network.downloadHistory.count, 2)
        XCTAssertEqual(network.uploadHistory.count, 2)

        // Fan assertions
        XCTAssertGreaterThanOrEqual(fan.fanCount, 0)
        XCTAssertGreaterThanOrEqual(fan.currentRPM, 0)

        // SystemInfo assertions
        XCTAssertFalse(sysInfo.chipName.isEmpty)
        XCTAssertGreaterThan(sysInfo.totalMemoryGB, 0)
        XCTAssertTrue(sysInfo.osVersion.hasPrefix("macOS "))
        XCTAssertTrue(sysInfo.uptimeFormatted.hasPrefix("up "))
        XCTAssertGreaterThan(sysInfo.cpuCoreCount, 0)

        // Process assertions
        XCTAssertFalse(topByCPU.isEmpty)
        XCTAssertLessThanOrEqual(topByCPU.count, 6)
        XCTAssertFalse(topByMemory.isEmpty)
        XCTAssertLessThanOrEqual(topByMemory.count, 6)
        if topByMemory.count >= 2 {
            XCTAssertGreaterThanOrEqual(topByMemory[0].memoryBytes, topByMemory[1].memoryBytes)
        }

        // Verify non-existent PID returns processNotFound error.
        let termResult = processProvider.terminateProcess(pid: 999_999, force: false)
        if case .failure(let error) = termResult {
            XCTAssertEqual(error as? MetricsStoreError, .processNotFound(999_999))
        } else {
            XCTFail("Expected processNotFound for bogus PID 999999")
        }

        // Emit live readings to test log for diagnostics.
        let cpuTempStr = cpu.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "nil"
        let gpuTempStr = gpu.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "nil"
        let gpuPowerStr = gpu.powerWatts.map { String(format: "%.2fW", $0) } ?? "nil"
        print(
            """
            [NisseCore Live Smoke]
              System: \(sysInfo.chipName) | \(sysInfo.totalMemoryGB)GB | \(sysInfo.osVersion) | \(sysInfo.uptimeFormatted) | CPU \(sysInfo.cpuCoreCount)c | GPU \(sysInfo.gpuCoreCount.map(String.init) ?? "n/a")c
              CPU: \(String(format: "%.1f%%", cpu.totalUsagePercent)) | Temp: \(cpuTempStr)
              GPU: \(String(format: "%.1f%%", gpu.utilizationPercent)) | Temp: \(gpuTempStr) | Power: \(gpuPowerStr)
              Memory: \(String(format: "%.1f%%", memory.usagePercent)) (\(memory.usedBytes / 1_073_741_824)GB / \(memory.totalBytes / 1_073_741_824)GB) | Pressure: \(memory.pressure.displayLabel)
              Disk: \(String(format: "%.1f%%", disk.usedPercent)) used | Free: \(disk.freeBytes / 1_000_000_000)GB / \(disk.totalBytes / 1_000_000_000)GB
              Network: \(network.interfaceName) (\(network.displayName))
              Fan: available=\(fan.isAvailable) count=\(fan.fanCount) rpm=\(fan.currentRPM) (\(fan.minRPM)-\(fan.maxRPM)) mode=\(fan.mode.rawValue)
              Top Process (Mem): \(topByMemory.first?.name ?? "none") (PID \(topByMemory.first?.pid ?? 0))
            """
        )
    }

    @MainActor
    func testMetricsStoreLivePollingLifecycle() async throws {
        let store = MetricsStore()
        XCTAssertEqual(store.menuBar, .placeholder)
        XCTAssertEqual(store.popover, .placeholder)
        XCTAssertEqual(store.processSort, .cpu)

        store.startMenuBarPolling()
        store.setPopoverVisible(true)

        // Wait briefly for the immediate background popover sample to publish to @MainActor.
        for _ in 0..<25 {
            if store.popover.systemInfo.totalMemoryGB > 0 {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertGreaterThan(store.popover.systemInfo.totalMemoryGB, 0)
        XCTAssertGreaterThan(store.popover.cpu.coreCount, 0)
        XCTAssertGreaterThan(store.menuBar.memoryUsagePercent, 0)

        store.processSort = .memory
        XCTAssertEqual(store.processSort, .memory)

        let result = store.terminateProcess(pid: 999_999, force: false)
        if case .success = result {
            XCTFail("Expected terminateProcess for non-existent PID to fail")
        }

        store.setPopoverVisible(false)
        store.stopMenuBarPolling()

        // Allow any already-dispatched sample to settle, then verify popover polling stops.
        try await Task.sleep(nanoseconds: 250_000_000)
        let countAfterClose = store.popoverSampleCountForTesting
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(
            store.popoverSampleCountForTesting,
            countAfterClose,
            "Popover polling must stop after setPopoverVisible(false)"
        )
    }
}
