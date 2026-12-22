import AppKit
import Combine
import NisseCore
import SwiftUI

/// One shown message. The id differs even when the same text is posted twice.
struct Toast: Equatable {
    let id: Int
    let message: String
}

/// Turns every message the store posts into a distinct toast, so repeating an
/// action restarts the dismiss timer even though the text is unchanged.
@MainActor
final class ToastModel: ObservableObject {
    @Published private(set) var current: Toast?
    private var lastID = 0
    private var subscription: AnyCancellable?

    init(store: MetricsStore) {
        // `@Published` emits on every assignment, including equal values.
        subscription = store.$lastActionMessage.sink { [weak self] message in
            self?.show(message)
        }
    }

    private func show(_ message: String?) {
        guard let message else {
            if current != nil { current = nil }
            return
        }
        lastID += 1
        current = Toast(id: lastID, message: message)
    }
}

/// Dismissible feedback for the last action; hides itself after a few seconds.
struct ToastView: View {
    let toast: Toast?
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let toast {
                bubble(toast.message)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: toast?.message)
        .task(id: toast?.id) {
            guard let message = toast?.message else { return }
            AccessibilityNotification.Announcement(message).post()
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            onDismiss()
        }
    }

    private func bubble(_ message: String) -> some View {
        HStack(spacing: 8) {
            Text(message)
                .font(Theme.pillFont)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss message")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        .padding(.bottom, 8)
        .padding(.horizontal, 8)
    }
}
