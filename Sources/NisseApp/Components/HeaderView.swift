import NisseCore
import SwiftUI

/// System info pills plus the refresh/quit menu.
struct HeaderView: View {
    let info: SystemInfo
    let onRefresh: () -> Void
    let onQuit: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Pill(text: chipName)
            if info.totalMemoryGB > 0 {
                Pill(text: "\(info.totalMemoryGB) GB")
            }
            Pill(text: osVersion)
            // Uptime is the only pill allowed to truncate when space runs out.
            Pill(text: uptime, isFlexible: true)
                .help(uptime)
            Spacer(minLength: 0)
            Menu {
                Button("Refresh Now", systemImage: "arrow.clockwise", action: onRefresh)
                Divider()
                Button("Quit Nisse", systemImage: "power", action: onQuit)
            } label: {
                IconLabel(systemName: "ellipsis.circle", size: 13)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Nisse menu")
        }
    }

    private var chipName: String {
        info.chipName.hasPrefix("Apple M") ? String(info.chipName.dropFirst("Apple ".count)) : info.chipName
    }

    private var osVersion: String {
        info.osVersion.hasPrefix("macOS") ? info.osVersion : "macOS \(info.osVersion)"
    }

    private var uptime: String {
        let value = info.uptimeFormatted
        if value.isEmpty || value == "—" { return "—" }
        return value.hasPrefix("up") ? value : "up \(value)"
    }
}
