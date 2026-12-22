import XCTest
@testable import NisseCore

final class NisseCoreTests: XCTestCase {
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

    @MainActor
    func testMetricsStoreStubContract() {
        let store = MetricsStore()
        XCTAssertEqual(store.menuBar, .placeholder)
        XCTAssertEqual(store.popover, .placeholder)
        XCTAssertEqual(store.processSort, .cpu)

        store.startMenuBarPolling()
        store.setPopoverVisible(true)
        store.refreshNow()
        store.setPopoverVisible(false)
        store.stopMenuBarPolling()

        store.setFanMode(.cool)
        XCTAssertEqual(store.popover.fan.mode, .cool)
        XCTAssertEqual(store.lastActionMessage, "Fan mode set to Cool")

        let result = store.terminateProcess(pid: 9999, force: false)
        if case .success = result {
            XCTFail("Expected stub terminateProcess to return failure")
        }
    }
}
