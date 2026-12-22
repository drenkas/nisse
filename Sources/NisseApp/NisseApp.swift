import NisseCore
import SwiftUI

@main
struct NisseApp: App {
    @StateObject private var store = MetricsStore()

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 8) {
                Text("Nisse")
                    .font(.headline)
                Text(String(format: "CPU %.0f%% • RAM %.0f%%", store.menuBar.cpuUsagePercent, store.menuBar.memoryUsagePercent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Button("Quit Nisse") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .padding(12)
            .frame(width: 240)
            .onAppear {
                store.startMenuBarPolling()
                store.setPopoverVisible(true)
            }
            .onDisappear {
                store.setPopoverVisible(false)
            }
        } label: {
            Text(String(format: "CPU %.0f%%", store.menuBar.cpuUsagePercent))
        }
        .menuBarExtraStyle(.window)
    }
}
