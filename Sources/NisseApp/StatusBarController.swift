import AppKit
import Combine
import NisseCore
import SwiftUI

/// Owns the status item, its popover and the right-click menu.
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let store: MetricsStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let contextMenu = NSMenu()
    private var readingSubscription: AnyCancellable?
    private var lastCloseTimestamp: TimeInterval = 0

    init(store: MetricsStore) {
        self.store = store
        super.init()
        configurePopover()
        configureContextMenu()
        configureStatusItem()
    }

    // MARK: - Setup

    private func configureStatusItem() {
        statusItem.autosaveName = "NisseStatusItem"
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        // Compare rounded readings so the item is only redrawn when a visible digit changes.
        readingSubscription = store.$menuBar
            .map(StatusReading.init)
            .removeDuplicates()
            .sink { [weak self] reading in
                self?.render(reading)
            }
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
    }

    private func configureContextMenu() {
        let refresh = NSMenuItem(title: "Refresh Now", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        let quit = NSMenuItem(title: "Quit Nisse", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        contextMenu.items = [refresh, .separator(), quit]
    }

    private func render(_ reading: StatusReading) {
        guard let button = statusItem.button else { return }
        button.image = StatusItemRenderer.image(for: reading)
        button.setAccessibilityLabel(reading.accessibilityLabel)
    }

    // MARK: - Actions

    @objc private func handleClick() {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true
        if isSecondary {
            showContextMenu()
        } else {
            togglePopover(eventTimestamp: event?.timestamp)
        }
    }

    private func showContextMenu() {
        popover.performClose(nil)
        // Attaching the menu only for this click keeps left-click free for the popover.
        statusItem.menu = contextMenu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func togglePopover(eventTimestamp: TimeInterval?) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // A transient popover may already have closed itself in response to this same click.
        if let eventTimestamp, eventTimestamp - lastCloseTimestamp < 0.05 { return }
        guard let button = statusItem.button else { return }

        // The view tree only exists while the popover is open, so background
        // menu bar polling never re-evaluates SwiftUI bodies.
        let controller = NSHostingController(rootView: PopoverView(store: store))
        controller.sizingOptions = .preferredContentSize
        popover.contentViewController = controller

        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        controller.view.window?.makeKey()
    }

    @objc private func refreshNow() {
        store.refreshNow()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        store.setPopoverVisible(true)
    }

    func popoverWillClose(_ notification: Notification) {
        lastCloseTimestamp = ProcessInfo.processInfo.systemUptime
    }

    func popoverDidClose(_ notification: Notification) {
        // Ignore a late close notification if the popover was reopened mid-animation.
        guard !popover.isShown else { return }
        store.setPopoverVisible(false)
        store.lastActionMessage = nil
        popover.contentViewController = nil
    }
}
