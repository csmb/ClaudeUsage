import Foundation

/// Manages the adaptive polling timer.
///
/// - Default interval: 5 minutes (adjusted by AppState based on utilization)
/// - The timer fires on the main run loop to avoid threading surprises.
/// - Stopped means stopped: a refresh that finishes after `stop()` (sleep,
///   quit) can change the interval but never restarts the timer.

final class PollingManager {

    var onTick: (() -> Void)?

    private(set) var isRunning = false
    private(set) var interval: TimeInterval = 300

    private var timer:      Timer?
    private var retryTimer: Timer?

    var hasScheduledTimer: Bool { timer != nil }
    var hasPendingRetry:   Bool { retryTimer != nil }

    // MARK: - Start / Stop

    func start() {
        isRunning = true
        cancelRetry()
        scheduleTimer()
        // Fire immediately so the UI is populated without waiting
        onTick?()
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        cancelRetry()
    }

    // MARK: - Adaptive Interval

    func updateInterval(_ newInterval: TimeInterval) {
        let clamped = max(30, min(300, newInterval))
        guard clamped != interval else { return }
        interval = clamped
        if isRunning { scheduleTimer() }
    }

    // MARK: - Quick retry

    /// One extra tick after `delay`, for a failure a retry may soon fix
    /// (e.g. the network not back yet after wake). Ignored while stopped.
    func scheduleRetry(after delay: TimeInterval) {
        guard isRunning else { return }
        cancelRetry()
        let retry = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.retryTimer = nil
                self?.onTick?()
            }
        }
        RunLoop.main.add(retry, forMode: .common)
        retryTimer = retry
    }

    func cancelRetry() {
        retryTimer?.invalidate()
        retryTimer = nil
    }

    // MARK: - Private

    private func scheduleTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick?() }
        }
        timer.tolerance = min(10, interval / 10)
        // Allow the timer to fire even when the user is scrolling in the popover
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
