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
        XCTAssertEqual(entry.processCount, 1)
        XCTAssertEqual(entry.memberPIDs, [1234])
    }

    func testOutermostAppBundlePathAndDisplayName() {
        XCTAssertEqual(
            ProcessProvider.outermostAppBundlePath(
                from: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/130/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
            ),
            "/Applications/Google Chrome.app"
        )
        XCTAssertEqual(
            ProcessProvider.outermostAppBundlePath(
                from: "/System/Applications/Safari.app/Contents/MacOS/Safari"
            ),
            "/System/Applications/Safari.app"
        )
        XCTAssertEqual(
            ProcessProvider.outermostAppBundlePath(from: "/Applications/Ghostty.app"),
            "/Applications/Ghostty.app"
        )
        XCTAssertEqual(
            ProcessProvider.outermostAppBundlePath(from: "/Applications/Ghostty.app/"),
            "/Applications/Ghostty.app"
        )

        XCTAssertNil(ProcessProvider.outermostAppBundlePath(from: "WindowServer"))
        XCTAssertNil(ProcessProvider.outermostAppBundlePath(from: "/usr/local/bin/codex"))
        XCTAssertNil(ProcessProvider.outermostAppBundlePath(from: "/usr/bin/my.application"))
        XCTAssertNil(ProcessProvider.outermostAppBundlePath(from: "/Applications/.app/Contents/MacOS/foo"))
        XCTAssertNil(ProcessProvider.outermostAppBundlePath(from: ""))

        XCTAssertEqual(
            ProcessProvider.appDisplayName(forBundlePath: "/Applications/Google Chrome.app"),
            "Google Chrome"
        )
        XCTAssertEqual(
            ProcessProvider.appDisplayName(forBundlePath: "/System/Applications/Safari.app"),
            "Safari"
        )
    }

    func testProcessGroupingAggregation() {
        let ownUID: uid_t = 501
        let rootUID: uid_t = 0

        let samples: [ProcessProvider.RawProcessSample] = [
            // Chrome helpers + main app (intentionally unsorted; main app has lower memory than renderer).
            .init(
                pid: 2050,
                uid: ownUID,
                name: "Google Chrome Helper (Renderer)",
                executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
                memoryBytes: 800_000_000,
                cpuPercent: 18.5
            ),
            .init(
                pid: 2001,
                uid: ownUID,
                name: "Google Chrome",
                executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                memoryBytes: 300_000_000,
                cpuPercent: 4.5
            ),
            .init(
                pid: 2010,
                uid: ownUID,
                name: "Google Chrome",
                executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                memoryBytes: 100_000_000,
                cpuPercent: 1.0
            ),
            // App with only helper processes running (no Contents/MacOS/ main binary -> pick highest memory PID).
            .init(
                pid: 3100,
                uid: ownUID,
                name: "Electron Helper",
                executablePath: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper",
                memoryBytes: 250_000_000,
                cpuPercent: 2.0
            ),
            .init(
                pid: 3105,
                uid: ownUID,
                name: "Electron Helper (GPU)",
                executablePath: "/Applications/Slack.app/Contents/Frameworks/Slack Helper (GPU).app/Contents/MacOS/Slack Helper (GPU)",
                memoryBytes: 450_000_000,
                cpuPercent: 3.0
            ),
            // Non-.app processes grouped by name.
            .init(
                pid: 400,
                uid: rootUID,
                name: "WindowServer",
                executablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer",
                memoryBytes: 600_000_000,
                cpuPercent: 9.0
            ),
            .init(
                pid: 5001,
                uid: ownUID,
                name: "codex",
                executablePath: "/usr/local/bin/codex",
                memoryBytes: 120_000_000,
                cpuPercent: 1.5
            ),
            .init(
                pid: 5002,
                uid: ownUID,
                name: "codex",
                executablePath: "/usr/local/bin/codex",
                memoryBytes: 280_000_000,
                cpuPercent: 2.5
            )
        ]

        let byMemory = ProcessProvider.aggregate(
            samples,
            currentUID: ownUID,
            sortedBy: .memory,
            limit: 6,
            localizedNameForPID: { pid in
                pid == 2001 ? "Chrome Localized" : nil
            }
        )

        XCTAssertEqual(byMemory.count, 4)

        // 1. Chrome: 1.2 GB total, 24.0% CPU, lowest main app PID (2001) selected, localized name used.
        let chrome = byMemory[0]
        XCTAssertEqual(chrome.pid, 2001)
        XCTAssertEqual(chrome.name, "Chrome Localized")
        XCTAssertEqual(chrome.memoryBytes, 1_200_000_000)
        XCTAssertEqual(chrome.cpuPercent, 24.0, accuracy: 0.001)
        XCTAssertEqual(chrome.processCount, 3)
        XCTAssertEqual(chrome.memberPIDs.first, 2001)
        XCTAssertEqual(Set(chrome.memberPIDs), Set([2001, 2010, 2050]))
        XCTAssertTrue(chrome.isOwnUser)

        // 2. Slack: 700 MB total, 5.0% CPU, highest-memory helper PID (3105) selected.
        let slack = byMemory[1]
        XCTAssertEqual(slack.pid, 3105)
        XCTAssertEqual(slack.name, "Slack")
        XCTAssertEqual(slack.memoryBytes, 700_000_000)
        XCTAssertEqual(slack.cpuPercent, 5.0, accuracy: 0.001)
        XCTAssertEqual(slack.processCount, 2)
        XCTAssertEqual(slack.memberPIDs, [3105, 3100])
        XCTAssertTrue(slack.isOwnUser)

        // 3. WindowServer: 600 MB, root UID -> isOwnUser == false.
        let windowServer = byMemory[2]
        XCTAssertEqual(windowServer.pid, 400)
        XCTAssertEqual(windowServer.name, "WindowServer")
        XCTAssertEqual(windowServer.processCount, 1)
        XCTAssertEqual(windowServer.memberPIDs, [400])
        XCTAssertFalse(windowServer.isOwnUser)

        // 4. codex: 400 MB total, 4.0% CPU, primary PID is highest-memory member (5002).
        let codex = byMemory[3]
        XCTAssertEqual(codex.pid, 5002)
        XCTAssertEqual(codex.name, "codex")
        XCTAssertEqual(codex.memoryBytes, 400_000_000)
        XCTAssertEqual(codex.cpuPercent, 4.0, accuracy: 0.001)
        XCTAssertEqual(codex.processCount, 2)
        XCTAssertEqual(codex.memberPIDs, [5002, 5001])

        // Overflow-safe memory summation check.
        let overflowSamples: [ProcessProvider.RawProcessSample] = [
            .init(pid: 10, uid: ownUID, name: "big", executablePath: "/usr/bin/big", memoryBytes: UInt64.max - 10, cpuPercent: 1.0),
            .init(pid: 11, uid: ownUID, name: "big", executablePath: "/usr/bin/big", memoryBytes: 100, cpuPercent: 1.0)
        ]
        let overflowAggregated = ProcessProvider.aggregate(
            overflowSamples,
            currentUID: ownUID,
            sortedBy: .memory,
            limit: 6
        )
        XCTAssertEqual(overflowAggregated.first?.memoryBytes, UInt64.max)
    }

    func testProcessGroupingSeparatesByUID() {
        let ownUID: uid_t = 501
        let rootUID: uid_t = 0

        let samples: [ProcessProvider.RawProcessSample] = [
            // Same .app bundle running under root and under current user must remain separate groups.
            .init(
                pid: 1001,
                uid: rootUID,
                name: "SharedApp",
                executablePath: "/Applications/SharedApp.app/Contents/MacOS/SharedApp",
                memoryBytes: 500_000_000,
                cpuPercent: 10.0
            ),
            .init(
                pid: 1002,
                uid: ownUID,
                name: "SharedApp",
                executablePath: "/Applications/SharedApp.app/Contents/MacOS/SharedApp",
                memoryBytes: 300_000_000,
                cpuPercent: 5.0
            ),
            // Same non-.app process name running under root and under current user must remain separate groups.
            .init(
                pid: 2001,
                uid: rootUID,
                name: "python3",
                executablePath: "/usr/bin/python3",
                memoryBytes: 200_000_000,
                cpuPercent: 4.0
            ),
            .init(
                pid: 2002,
                uid: ownUID,
                name: "python3",
                executablePath: "/usr/bin/python3",
                memoryBytes: 150_000_000,
                cpuPercent: 2.0
            )
        ]

        let grouped = ProcessProvider.aggregate(
            samples,
            currentUID: ownUID,
            sortedBy: .memory,
            limit: 6
        )

        XCTAssertEqual(grouped.count, 4)

        XCTAssertEqual(grouped[0].pid, 1001)
        XCTAssertEqual(grouped[0].name, "SharedApp")
        XCTAssertEqual(grouped[0].memberPIDs, [1001])
        XCTAssertFalse(grouped[0].isOwnUser)

        XCTAssertEqual(grouped[1].pid, 1002)
        XCTAssertEqual(grouped[1].name, "SharedApp")
        XCTAssertEqual(grouped[1].memberPIDs, [1002])
        XCTAssertTrue(grouped[1].isOwnUser)

        XCTAssertEqual(grouped[2].pid, 2001)
        XCTAssertEqual(grouped[2].name, "python3")
        XCTAssertEqual(grouped[2].memberPIDs, [2001])
        XCTAssertFalse(grouped[2].isOwnUser)

        XCTAssertEqual(grouped[3].pid, 2002)
        XCTAssertEqual(grouped[3].name, "python3")
        XCTAssertEqual(grouped[3].memberPIDs, [2002])
        XCTAssertTrue(grouped[3].isOwnUser)
    }

    func testProcessProviderDeltaInfoWarmupAndReset() {
        let provider = ProcessProvider()

        let first = provider.sampleTopProcessesWithDeltaInfo(sortedBy: .cpu, limit: 6)
        XCTAssertFalse(first.entries.isEmpty)
        XCTAssertFalse(first.hasCPUDelta, "Initial sample has no baseline and must report hasCPUDelta == false")

        Thread.sleep(forTimeInterval: 0.05)

        let second = provider.sampleTopProcessesWithDeltaInfo(sortedBy: .cpu, limit: 6)
        XCTAssertFalse(second.entries.isEmpty)
        XCTAssertTrue(second.hasCPUDelta, "Follow-up sample within 15s must report hasCPUDelta == true")

        provider.resetBaseline()
        let afterReset = provider.sampleTopProcessesWithDeltaInfo(sortedBy: .cpu, limit: 6)
        XCTAssertFalse(afterReset.hasCPUDelta, "Sample after resetBaseline() must report hasCPUDelta == false")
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
        XCTAssertTrue(args[1].contains("mktemp /Library/PrivilegedHelperTools/.com.nisse.fan-helper.XXXXXX"))
        XCTAssertFalse(args[1].contains(".com.nisse.fan-helper.tmp"))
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
        XCTAssertTrue(FanProvider.isValidUsername("_service"))

        XCTAssertFalse(FanProvider.isValidUsername(""))
        XCTAssertFalse(FanProvider.isValidUsername("-foo"))
        XCTAssertFalse(FanProvider.isValidUsername(".foo"))
        XCTAssertFalse(FanProvider.isValidUsername("ALL"))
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

        // Group termination must also reject when self PID appears in memberPIDs.
        let groupSoft = provider.terminateProcessGroup(pids: [999_998, selfPID], primaryPID: 999_998, force: false)
        if case .failure(let error) = groupSoft {
            XCTAssertEqual(error as? MetricsStoreError, .cannotTerminateSelf)
        } else {
            XCTFail("Expected cannotTerminateSelf when self PID is in memberPIDs (soft)")
        }

        let groupForce = provider.terminateProcessGroup(pids: [999_998, selfPID], primaryPID: 999_998, force: true)
        if case .failure(let error) = groupForce {
            XCTAssertEqual(error as? MetricsStoreError, .cannotTerminateSelf)
        } else {
            XCTFail("Expected cannotTerminateSelf when self PID is in memberPIDs (force)")
        }

        // Invalid primaryPID (<= 0) must return processNotFound.
        let invalidPrimary = provider.terminateProcessGroup(pids: [999_998], primaryPID: 0, force: false)
        if case .failure(let error) = invalidPrimary {
            XCTAssertEqual(error as? MetricsStoreError, .processNotFound(0))
        } else {
            XCTFail("Expected processNotFound for primaryPID <= 0")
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

    @MainActor
    func testMetricsStoreProcessesPauseAndThrottling() async throws {
        let store = MetricsStore(processRefreshInterval: 4.0)
        XCTAssertFalse(store.isProcessesPaused)
        XCTAssertEqual(store.processRefreshInterval, 4.0)

        store.setPopoverVisible(true)

        // Wait for the immediate initial sample to publish.
        for _ in 0..<25 {
            if store.processSampleCountForTesting >= 1 {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(store.processSampleCountForTesting, 1)

        // Pause Top Processes updates (simulating mouse hover).
        store.setProcessesPaused(true)
        XCTAssertTrue(store.isProcessesPaused)

        let frozenProcesses = store.popover.topProcesses
        let popoverSamplesBefore = store.popoverSampleCountForTesting
        let processSamplesBefore = store.processSampleCountForTesting

        // Wait for at least one periodic 1.0s popover tick to fire while paused.
        try await Task.sleep(nanoseconds: 1_350_000_000)

        XCTAssertGreaterThan(
            store.popoverSampleCountForTesting,
            popoverSamplesBefore,
            "Non-process popover metrics must continue updating every 1.0s while processes are paused"
        )
        XCTAssertEqual(
            store.processSampleCountForTesting,
            processSamplesBefore,
            "Top Processes must not be re-sampled during periodic ticks while paused"
        )
        XCTAssertEqual(
            store.popover.topProcesses,
            frozenProcesses,
            "popover.topProcesses must remain frozen while paused"
        )

        // Group termination via MetricsStore must also protect self when getpid() is a member.
        let selfEntry = ProcessEntry(
            pid: 999_997,
            name: "NisseGroup",
            memoryBytes: 1024,
            cpuPercent: 0.5,
            isOwnUser: true,
            processCount: 2,
            memberPIDs: [999_997, getpid()]
        )
        let selfTermResult = store.terminateProcess(selfEntry, force: false)
        if case .failure(let error) = selfTermResult {
            XCTAssertEqual(error as? MetricsStoreError, .cannotTerminateSelf)
        } else {
            XCTFail("Expected cannotTerminateSelf for ProcessEntry containing own PID")
        }

        store.setProcessesPaused(false)
        XCTAssertFalse(store.isProcessesPaused)
        store.setPopoverVisible(false)
    }

    @MainActor
    func testMetricsStoreWarmupDoesNotTriggerCooldown() async throws {
        let store = MetricsStore(processRefreshInterval: 4.0)
        store.setPopoverVisible(true)

        // Wait for the immediate warm-up sample (hasCPUDelta == false).
        for _ in 0..<25 {
            if store.processSampleCountForTesting >= 1 {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(store.processSampleCountForTesting, 1)

        // Because the warm-up sample had hasCPUDelta == false, the 1.0s popover tick must
        // sample processes immediately without waiting for the 4.0s cooldown.
        for _ in 0..<30 {
            if store.processSampleCountForTesting >= 2 {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(
            store.processSampleCountForTesting,
            2,
            "Warm-up sample (hasCPUDelta == false) must not trigger the 4s cooldown"
        )

        // After the second sample (hasCPUDelta == true), the 4.0s cooldown must be enforced.
        let popoverSamplesBefore = store.popoverSampleCountForTesting
        try await Task.sleep(nanoseconds: 1_350_000_000)
        XCTAssertGreaterThan(
            store.popoverSampleCountForTesting,
            popoverSamplesBefore,
            "Popover telemetry ticks must continue every 1.0s during process cooldown"
        )
        XCTAssertEqual(
            store.processSampleCountForTesting,
            2,
            "Process sampling must respect the 4s cooldown after a valid CPU delta sample"
        )

        store.setPopoverVisible(false)
    }
}
