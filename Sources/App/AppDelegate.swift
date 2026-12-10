import AppKit

/// Handles app lifecycle events that SwiftUI's @main doesn't cover:
/// - Sleep / wake (pause/resume polling)
/// - Launch / exit logging (see LifecycleLog)
final class AppDelegate: NSObject, NSApplicationDelegate {

    var appState              = AppState()   // eager init — must exist before SwiftUI reads body
    var statusItemController:  StatusItemController!
    var demoSession:           DemoSession?

    private var logsLifecycle = false

    /// Unit tests run inside the app. They must not poll the real API or write
    /// the installed copy's caches (same bundle ID), and they end the app
    /// without quitting, which the lifecycle log would call a crash.
    static var isUnitTestHost: Bool {
        ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("XCTest") }
    }
    /// The delayed start after wake, cancelled if the Mac sleeps again first.
    private var pendingWakeStart: DispatchWorkItem?
    private var quitReason    = "quit from the app"

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {

        // Screenshot run: synthetic data, no polling, no keychain reads.
        if let config = DemoMode.current {
            if let name = config.appearance { NSApp.appearance = NSAppearance(named: name) }
            statusItemController = StatusItemController(appState: appState)
            demoSession = DemoSession(config: config, controller: statusItemController)
            demoSession?.start()
            return
        }

        let isTestHost = Self.isUnitTestHost
        logsLifecycle = !isTestHost
        if logsLifecycle { LifecycleLog.start() }

        // Wire up the menu bar icon + popover
        statusItemController = StatusItemController(appState: appState)
        guard !isTestHost else { return }

        // Start the polling loop (fires immediately, then on schedule).
        // KeychainService serves its cached token until it is within its
        // expiry buffer; an early CLI rotation surfaces as a 401, which
        // re-reads the keychain on retry.
        appState.polling.start()

        // Listen for sleep/wake
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    // MARK: - Sleep / Wake

    @objc private func systemWillSleep(_ notification: Notification) {
        pendingWakeStart?.cancel()
        pendingWakeStart = nil
        appState.polling.stop()
    }

    @objc private func systemDidWake(_ notification: Notification) {
        // Brief delay lets the network come back up; if it isn't back yet,
        // AppState retries quickly.
        pendingWakeStart?.cancel()
        let start = DispatchWorkItem { [weak self] in
            self?.pendingWakeStart = nil
            self?.appState.polling.start()
        }
        pendingWakeStart = start
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: start)
    }

    // MARK: - Termination

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Only here is the quit Apple Event (if any) still being handled.
        quitReason = LifecycleLog.currentQuitReason()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.polling.stop()
        if logsLifecycle { LifecycleLog.recordExit(quitReason) }
    }
}
