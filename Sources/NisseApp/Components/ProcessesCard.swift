import NisseCore
import SwiftUI

/// Sortable table of the heaviest processes with per-row actions.
struct ProcessesCard: View {
    let processes: [ProcessEntry]
    let sort: ProcessSortField
    let onSort: (ProcessSortField) -> Void
    let onCopyPID: (Int32) -> Void
    let onTerminate: (_ process: ProcessEntry, _ force: Bool) -> Void
    /// Reports whether the pointer is over the card, so the list can hold still under it.
    let onHoverChange: (Bool) -> Void

    private static let rowCount = 5
    fileprivate static let rowHeight: CGFloat = 24
    fileprivate static let memoryWidth: CGFloat = 68
    fileprivate static let cpuWidth: CGFloat = 66
    fileprivate static let menuWidth: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text("Top Processes")
                    .font(Theme.labelFont)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                SortButton(title: "Memory", isActive: sort == .memory) { onSort(.memory) }
                    .frame(width: Self.memoryWidth, alignment: .trailing)
                SortButton(title: "% CPU", isActive: sort == .cpu) { onSort(.cpu) }
                    .frame(width: Self.cpuWidth, alignment: .trailing)
                Color.clear.frame(width: Self.menuWidth, height: 1)
            }
            .frame(height: 20)

            // Fixed height keeps the popover from resizing as the list changes.
            VStack(spacing: 0) {
                if processes.isEmpty {
                    Text("Collecting processes…")
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(visibleProcesses) { process in
                        ProcessRow(process: process, onCopyPID: onCopyPID, onTerminate: onTerminate)
                    }
                }
            }
            .frame(height: Self.rowHeight * CGFloat(Self.rowCount), alignment: .top)
        }
        .cardSurface()
        .fixedSize(horizontal: false, vertical: true)
        .onHover { onHoverChange($0) }
        // Closing the popover under the pointer may never deliver a hover exit.
        .onDisappear { onHoverChange(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Top Processes")
    }

    /// Re-sorted locally so a column click responds before the next telemetry tick.
    private var visibleProcesses: ArraySlice<ProcessEntry> {
        let sorted = switch sort {
        case .cpu: processes.sorted { $0.cpuPercent > $1.cpuPercent }
        case .memory: processes.sorted { $0.memoryBytes > $1.memoryBytes }
        }
        return sorted.prefix(Self.rowCount)
    }
}

private struct SortButton: View {
    let title: String
    let isActive: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                if isActive {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Theme.amber)
                }
                Text(title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive || isHovered ? Theme.textPrimary : Theme.textSecondary)
            }
            .fixedSize()
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Sort by \(title)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct ProcessRow: View {
    let process: ProcessEntry
    let onCopyPID: (Int32) -> Void
    let onTerminate: (_ process: ProcessEntry, _ force: Bool) -> Void

    var body: some View {
        let memory = Format.bytes(process.memoryBytes, base: .binary).text
        let cpu = Format.processCPU(process.cpuPercent)

        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(process.name)
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.textPrimary.opacity(0.9))
                    .truncationMode(.middle)
                    .help(process.name)
                if isGroup {
                    Text(verbatim: "×\(process.processCount)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        // The name truncates first; the count always stays whole.
                        .fixedSize()
                        .padding(.leading, 5)
                        .help("\(process.processCount) processes combined")
                }
                Spacer(minLength: 8)
                Text(memory)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: ProcessesCard.memoryWidth, alignment: .trailing)
                Text(cpu)
                    .foregroundStyle(cpuColor)
                    .frame(width: ProcessesCard.cpuWidth, alignment: .trailing)
            }
            .font(.system(size: 12))
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(process.name)
            .accessibilityValue("\(isGroup ? "\(process.processCount) processes, " : "")Memory \(memory), CPU \(cpu)%")

            Menu {
                // Verbatim avoids locale grouping separators in the PID.
                Button { onCopyPID(process.pid) } label: { Text(verbatim: "Copy PID (\(process.pid))") }
                Divider()
                Section {
                    Button("Terminate") { onTerminate(process, false) }
                    Button(role: .destructive) { onTerminate(process, true) } label: {
                        Text(verbatim: isGroup ? "Force Kill (\(process.processCount))" : "Force Kill")
                    }
                } header: {
                    if let protectionReason { Text(protectionReason) }
                }
                .disabled(protectionReason != nil)
            } label: {
                IconLabel(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: ProcessesCard.menuWidth, alignment: .trailing)
            .accessibilityLabel("Actions for \(process.name)")
        }
        .frame(height: ProcessesCard.rowHeight)
    }

    /// Whether the row sums several processes of one app.
    private var isGroup: Bool { process.processCount > 1 }

    /// Why this process must not be signalled from here, or `nil` when it can be.
    private var protectionReason: String? {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let isSelf = process.pid == myPID || process.memberPIDs.contains(myPID)
        if isSelf { return "Nisse can’t end itself here" }
        // The system rejects signals to processes owned by other users.
        if !process.isOwnUser { return "Owned by another user" }
        return nil
    }

    private var cpuColor: Color {
        switch process.cpuPercent {
        case 60...: Theme.coral
        case 30..<60: Theme.amber
        default: Theme.textSecondary
        }
    }
}
