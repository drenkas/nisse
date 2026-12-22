import AppKit
import NisseCore

/// Entry point. Nisse is a pure menu bar agent, so it runs a plain AppKit
/// application instead of a SwiftUI `App` scene.
@main
enum NisseApp {
    /// `NSApplication.delegate` is weak, so the delegate is retained here.
    @MainActor private static let delegate = AppDelegate()

    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = MetricsStore()
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBarController = StatusBarController(store: store)
        store.startMenuBarPolling()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.setPopoverVisible(false)
        store.stopMenuBarPolling()
    }
}
