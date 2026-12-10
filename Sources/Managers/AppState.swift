import Foundation
import Combine
import AppKit
import UserNotifications

/// Single source of truth for the app.
/// Published properties drive both the menu bar icon and the popover.
@MainActor
final class AppState: ObservableObject {

    // MARK: - Published State

    @Published var usageResponse: UsageResponse?      = nil
    @Published var fetchedAt:     Date?               = nil
    @Published var isLoading:     Bool                = false
    @Published var error:         String?             = nil
    @Published var isFromCache:   Bool                = false
    @Published var lastFetchedAt: Date?              = nil
    @Published var rateLimitedUntil: Date?           = nil

    private let refreshCooldown: TimeInterval = 30

    var canRefresh: Bool {
        if let rlUntil = rateLimitedUntil, Date() < rlUntil { return false }
        guard let last = lastFetchedAt else { return true }
        return Date().timeIntervalSince(last) >= refreshCooldown
    }

    var cooldownRemaining: Int {
        if let rlUntil = rateLimitedUntil {
            let remaining = Int(rlUntil.timeIntervalSinceNow)
            if remaining > 0 { return remaining }
        }
        guard let last = lastFetchedAt else { return 0 }
        return max(0, Int(refreshCooldown - Date().timeIntervalSince(last)))
    }

    // MARK: - Dependencies

    let settings       = AppSettings()
    /// The usage fetch; injectable so tests can drive refresh()'s failure paths.
    private let fetch: () async throws -> UsageFetchResult
    let cache          = CacheService()
    let history        = HistoryService()
    let polling:       PollingManager

    @Published var usageHistory: [UsageDataPoint] = []

    /// Quick retries after a transient failure, before falling back to the
    /// poll interval.
    static let retryDelays: [TimeInterval] = [10, 30, 60]
    private var transientFailures = 0
    private var consecutive429s   = 0
    private var cancellables: Set<AnyCancellable> = []

    // MARK: - Notification state

    private static let ledgerKey = "notificationLedger"
    /// Which thresholds each window has announced; persisted so a relaunch
    /// doesn't announce them again.
    private var ledger: NotificationLedger = {
        guard let data = UserDefaults.standard.data(forKey: AppState.ledgerKey),
              let saved = try? JSONDecoder().decode(NotificationLedger.self, from: data) else {
            return NotificationLedger()
        }
        return saved
    }()

    // MARK: - Init

    init(fetch: (() async throws -> UsageFetchResult)? = nil) {
        let api = APIService()
        self.fetch = fetch ?? { try await api.fetchUsage() }
        self.polling = PollingManager()
        polling.onTick = { [weak self] in
            Task { await self?.refresh() }
        }
        // Apply a new interval from Settings at once, not after the next
        // successful fetch. @Published emits before the property changes,
        // so use the emitted value.
        settings.$pollIntervalOverride
            .dropFirst()
            .sink { [weak self] override in
                guard let self else { return }
                self.polling.updateInterval(override > 0 ? override : self.utilizationLevel.pollInterval)
            }
            .store(in: &cancellables)

        // Screenshot runs render synthetic data and never touch disk, keychain
        // or network. See DemoMode.
        if let demo = DemoMode.current {
            let snapshot  = DemoData.snapshot(for: demo.scenario)
            usageResponse = snapshot.response
            usageHistory  = snapshot.history
            fetchedAt     = Date()
            return
        }

        // Warm up from cache immediately so the popover isn't blank on launch
        if let cached = cache.load() {
            self.usageResponse = cached.response
            self.fetchedAt     = cached.fetchedAt
            self.isFromCache   = true
        }
        usageHistory = history.points
    }

    // MARK: - Polling

    /// Starts (or restarts, after wake) polling at the normal interval, with a
    /// fresh set of quick retries: failures before sleep mustn't use up the
    /// ones meant for the network coming back after wake.
    func startPolling() {
        transientFailures = 0
        polling.updateInterval(normalPollInterval)
        polling.start()
    }

    // MARK: - Refresh

    func refresh() async {
        guard !DemoMode.isActive else { return }
        guard !isLoading, canRefresh else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let result = try await fetch()
            usageResponse = result.response
            fetchedAt     = Date()
            lastFetchedAt = Date()
            isFromCache      = false
            error            = nil
            rateLimitedUntil = nil
            transientFailures = 0
            consecutive429s   = 0
            polling.cancelRetry()
            cache.save(result.response)
            history.append(from: result.response)
            usageHistory = history.points

            // If the API tells us how many requests remain, log it
            if let remaining = result.rateLimit.remaining, let limit = result.rateLimit.limit {
                print("[AppState] Rate limit: \(remaining)/\(limit) remaining")
            }

            polling.updateInterval(normalPollInterval)

            checkNotifications(for: result.response)

        } catch APIError.rateLimited(let retryAfter) {
            consecutive429s += 1
            let backoff = Self.rateLimitBackoff(retryAfter: retryAfter, normalInterval: normalPollInterval,
                                                consecutive: consecutive429s)
            rateLimitedUntil = Date().addingTimeInterval(backoff)
            let mins = Int(backoff / 60)
            self.error = mins > 0 ? "Rate limited — retrying in \(mins)m" : "Rate limited"
            polling.updateInterval(backoff)
            // Retry exactly when the wait ends; a regular tick could land a
            // moment early, be refused, and add a whole interval.
            polling.scheduleRetry(after: backoff)
        } catch {
            self.error = error.localizedDescription
            // Keep showing cached data if available. A failure a retry could
            // soon fix (no network yet after wake) gets a few quick retries
            // instead of waiting out a whole interval.
            if (error as? APIError)?.isTransient == true, transientFailures < Self.retryDelays.count,
               polling.scheduleRetry(after: Self.retryDelays[transientFailures]) {
                transientFailures += 1
            }
        }
    }

    // MARK: - Computed Helpers

    /// How long to wait after a 429: never less than the normal interval (a
    /// short Retry-After must not speed polling up), doubling with each
    /// consecutive 429, capped at half an hour.
    static func rateLimitBackoff(retryAfter: TimeInterval, normalInterval: TimeInterval,
                                 consecutive: Int) -> TimeInterval {
        let base = max(retryAfter, normalInterval)
        return min(1800, base * pow(2, Double(max(consecutive, 1) - 1)))
    }

    /// The poll interval when nothing is wrong: the Settings override if set,
    /// otherwise the current utilization level's.
    var normalPollInterval: TimeInterval {
        settings.pollIntervalOverride > 0 ? settings.pollIntervalOverride : utilizationLevel.pollInterval
    }

    var utilizationLevel: UtilizationLevel {
        guard let r = usageResponse else { return .low }
        let now = Date()
        let f5h = r.fiveHour?.asOf(now).fraction ?? 0
        let f7d = r.sevenDay?.asOf(now).fraction ?? 0
        return UtilizationLevel(fraction: max(f5h, f7d))
    }

    /// Data older than this is shown as stale: two polls missed, plus slack.
    var staleAfter: TimeInterval { 2 * polling.interval + 60 }

    /// True when there is data and it is older than `staleAfter`.
    func isStale(at now: Date) -> Bool {
        guard usageResponse != nil, let at = fetchedAt else { return false }
        return now.timeIntervalSince(at) > staleAfter
    }

    /// Attributed string for the menu bar button, with each window color-coded
    /// independently. Windows past their reset read 0%; stale data is grey.
    func menuBarAttributedTitle(at now: Date) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)

        guard let r = usageResponse else {
            return NSAttributedString(string: "…", attributes: [
                .font: font, .foregroundColor: NSColor.secondaryLabelColor
            ])
        }

        let stale = isStale(at: now)
        func seg(_ window: UsageWindow?) -> NSAttributedString {
            let w = window?.asOf(now)
            let color = stale ? NSColor.secondaryLabelColor
                              : nsColor(for: UtilizationLevel(fraction: w?.fraction ?? 0))
            return NSAttributedString(string: "\(w?.percent ?? 0)%", attributes: [
                .font: font, .foregroundColor: color
            ])
        }

        let sep = NSAttributedString(string: " · ", attributes: [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor
        ])

        let result = NSMutableAttributedString()
        result.append(seg(r.fiveHour))
        result.append(sep)
        result.append(seg(r.sevenDay))
        return result
    }

    private func nsColor(for level: UtilizationLevel) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            switch level {
            case .low:
                return isDark
                    ? NSColor(red: 0.133, green: 0.773, blue: 0.369, alpha: 1) // #22C55E
                    : NSColor(red: 0.086, green: 0.396, blue: 0.204, alpha: 1) // #166534
            case .medium:
                return isDark
                    ? NSColor(red: 0.984, green: 0.749, blue: 0.141, alpha: 1) // #FBBF24
                    : NSColor(red: 0.573, green: 0.251, blue: 0.055, alpha: 1) // #92400E
            case .high:
                return isDark
                    ? NSColor(red: 0.984, green: 0.573, blue: 0.235, alpha: 1) // #FB923C
                    : NSColor(red: 0.604, green: 0.204, blue: 0.071, alpha: 1) // #9A3412
            case .critical:
                return isDark
                    ? NSColor(red: 0.973, green: 0.443, blue: 0.443, alpha: 1) // #F87171
                    : NSColor(red: 0.600, green: 0.106, blue: 0.106, alpha: 1) // #991B1B
            }
        }
    }

    var cacheAgeText: String? {
        guard isFromCache, let at = fetchedAt else { return nil }
        return Self.ageText(since: at, now: Date())
    }

    private static func ageText(since at: Date, now: Date) -> String {
        let mins = Int(now.timeIntervalSince(at) / 60)
        if mins < 1   { return "just now" }
        if mins == 1  { return "1 min ago" }
        if mins < 60  { return "\(mins) mins ago" }
        let hrs = mins / 60
        return "\(hrs)h ago"
    }

    /// Footer status line. Prioritizes the rate-limit wait, then flags cached
    /// or stale data with its age. Returns (text, isWarning).
    func statusLine(at now: Date) -> (text: String, isWarning: Bool)? {
        if let until = rateLimitedUntil, until > now {
            let remaining = Int(until.timeIntervalSince(now))
            let mins = remaining / 60
            let secs = remaining % 60
            let fmt: String
            if mins >= 1 {
                fmt = secs > 0 ? "\(mins)m \(secs)s" : "\(mins)m"
            } else {
                fmt = "\(secs)s"
            }
            return ("Rate limited · retrying in \(fmt)", true)
        }
        guard usageResponse != nil, let at = fetchedAt else { return nil }
        let stale = isStale(at: now)
        if isFromCache || stale {
            return ("\(isFromCache ? "Cached" : "Updated") · \(Self.ageText(since: at, now: now))", stale)
        }
        let f = DateFormatter()
        f.timeStyle = .short
        return ("Updated \(f.string(from: at))", false)
    }

    // MARK: - Notifications

    private func checkNotifications(for response: UsageResponse) {
        guard settings.notificationsEnabled else { return }
        let enabled = [(75, settings.notify75), (90, settings.notify90), (95, settings.notify95)]
            .filter(\.1).map(\.0)
        let windows: [(id: String, name: String, window: UsageWindow?)] = [
            ("five_hour", "5-hour", response.fiveHour),
            ("seven_day", "7-day", response.sevenDay),
        ]
        let readings = windows.compactMap { id, name, window in
            window.map { WindowReading(id: id, name: name, percent: $0.percent, resetsAt: $0.resetsAt) }
        }
        let before = ledger
        let alerts = ledger.alerts(for: readings, enabled: enabled)
        if ledger != before, let data = try? JSONEncoder().encode(ledger) {
            UserDefaults.standard.set(data, forKey: Self.ledgerKey)
        }
        for alert in alerts {
            sendNotification(
                title: "Claude \(alert.windowName) usage at \(alert.threshold)%",
                body:  "You've used \(alert.percent)% of your \(alert.windowName) limit."
            )
        }
    }

    private func sendNotification(title: String, body: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content   = UNMutableNotificationContent()
            content.title = title
            content.body  = body
            // trigger nil: deliver immediately
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

// MARK: - Threshold notifications

/// One window's current reading, for the notification check.
struct WindowReading {
    let id:       String   // "five_hour", "seven_day"
    let name:     String   // "5-hour", "7-day"
    let percent:  Int
    let resetsAt: Date?
}

struct ThresholdAlert: Equatable {
    let windowName: String
    let threshold:  Int
    let percent:    Int
}

/// The highest threshold each window has announced, so each crossing is
/// announced once per window (until it resets) and only the highest new one
/// is sent when several are crossed at once.
struct NotificationLedger: Codable, Equatable {

    struct Entry: Codable, Equatable {
        let resetsAt:  Date?
        let threshold: Int
    }

    private(set) var fired: [String: Entry] = [:]

    /// resets_at moves by a fraction of a second between polls; two windows
    /// of the same kind reset at least 5 hours apart.
    private static let sameWindowTolerance: TimeInterval = 3600

    mutating func alerts(for readings: [WindowReading], enabled: [Int]) -> [ThresholdAlert] {
        readings.compactMap { reading in
            if let entry = fired[reading.id],
               !Self.sameWindow(entry.resetsAt, reading.resetsAt) || reading.percent < entry.threshold {
                fired[reading.id] = nil   // a new window, or usage fell: re-arm
            }
            guard let crossed = enabled.filter({ reading.percent >= $0 }).max(),
                  crossed > (fired[reading.id]?.threshold ?? 0) else { return nil }
            fired[reading.id] = Entry(resetsAt: reading.resetsAt, threshold: crossed)
            return ThresholdAlert(windowName: reading.name, threshold: crossed, percent: reading.percent)
        }
    }

    private static func sameWindow(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil):         return true
        case let (a?, b?):       return abs(a.timeIntervalSince(b)) < sameWindowTolerance
        default:                 return false
        }
    }
}
