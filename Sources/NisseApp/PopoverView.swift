import AppKit
import NisseCore
import SwiftUI

/// Root view of the menu bar popover.
struct PopoverView: View {
    @ObservedObject private var store: MetricsStore
    @StateObject private var toasts: ToastModel

    init(store: MetricsStore) {
        self.store = store
        _toasts = StateObject(wrappedValue: ToastModel(store: store))
    }

    var body: some View {
        let snapshot = store.popover

        VStack(spacing: Theme.gridSpacing) {
            HeaderView(info: snapshot.systemInfo, onRefresh: store.refreshNow) {
                NSApp.terminate(nil)
            }

            cardRow {
                CPUCard(cpu: snapshot.cpu)
                GPUCard(gpu: snapshot.gpu)
            }
            cardRow {
                MemoryCard(memory: snapshot.memory)
                DiskCard(disk: snapshot.disk)
            }
            cardRow {
                NetworkCard(network: snapshot.network)
                FanCard(fan: snapshot.fan, onSelect: store.setFanMode)
            }

            ProcessesCard(
                processes: snapshot.topProcesses,
                sort: store.processSort,
                onSort: { store.processSort = $0 },
                onCopyPID: store.copyPID,
                onTerminate: terminate,
                onHoverChange: store.setProcessesPaused
            )
        }
        .padding(Theme.canvasPadding)
        .frame(width: Theme.popoverWidth)
        .overlay(alignment: .bottom) {
            // Overlaid rather than stacked, so showing it never resizes the popover.
            ToastView(toast: toasts.current) {
                store.lastActionMessage = nil
            }
            .padding(Theme.canvasPadding)
        }
        .background {
            ZStack {
                VisualEffectBackground(material: .hudWindow)
                // Keeps text contrast steady when the wallpaper behind is bright.
                Color.black.opacity(0.22)
            }
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }

    /// Two equal-width cards that share the height of the taller one.
    private func cardRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Theme.gridSpacing, content: content)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func terminate(_ process: ProcessEntry, force: Bool) {
        store.lastActionMessage = nil
        let result = store.terminateProcess(process, force: force)
        // The store normally reports its own outcome; this covers silent failures.
        if case .failure(let error) = result, store.lastActionMessage == nil {
            store.lastActionMessage = error.localizedDescription
        }
    }
}

#Preview {
    PopoverView(store: MetricsStore(menuBar: .preview, popover: .preview))
}
