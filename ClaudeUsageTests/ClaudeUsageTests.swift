import Testing
import Foundation
import SwiftUI
@testable import Claude_Usage

// MARK: - UtilizationLevel

struct UtilizationLevelTests {

    @Test @MainActor func levels_atBoundaries() {
        #expect(UtilizationLevel(fraction: 0.00)  == .low)
        #expect(UtilizationLevel(fraction: 0.499) == .low)
        #expect(UtilizationLevel(fraction: 0.50)  == .medium)
        #expect(UtilizationLevel(fraction: 0.749) == .medium)
        #expect(UtilizationLevel(fraction: 0.75)  == .high)
        #expect(UtilizationLevel(fraction: 0.899) == .high)
        #expect(UtilizationLevel(fraction: 0.90)  == .critical)
        #expect(UtilizationLevel(fraction: 1.00)  == .critical)
    }

    @Test @MainActor func pollIntervals() {
        #expect(UtilizationLevel.low.pollInterval      == 300)
        #expect(UtilizationLevel.medium.pollInterval   == 300)
        #expect(UtilizationLevel.high.pollInterval     == 180)
        #expect(UtilizationLevel.critical.pollInterval == 120)
    }
}

// MARK: - UsageWindow

struct UsageWindowTests {

    @Test func fractionFromUtilization() {
        let w = UsageWindow(utilization: 75.0, resetsAt: nil)
        #expect(w.fraction == 0.75)
        #expect(w.percent  == 75)
    }

    @Test func fractionClampsAt1() {
        let w = UsageWindow(utilization: 150.0, resetsAt: nil)
        #expect(w.fraction == 1.0)
    }

    @Test func percentRoundsCorrectly() {
        #expect(UsageWindow(utilization: 74.4, resetsAt: nil).percent == 74)
        #expect(UsageWindow(utilization: 74.5, resetsAt: nil).percent == 75)
    }
}

// MARK: - AppState.cacheAgeText

struct CacheAgeTextTests {

    @Test @MainActor func returnsNilWhenNotFromCache() {
        let state = AppState()
        state.isFromCache = false
        state.fetchedAt   = Date()
        #expect(state.cacheAgeText == nil)
    }

    @Test @MainActor func returnsNilWhenNoFetchedAt() {
        let state = AppState()
        state.isFromCache = true
        state.fetchedAt   = nil
        #expect(state.cacheAgeText == nil)
    }

    @Test @MainActor func justNow_underOneMinute() {
        let state = AppState()
        state.isFromCache = true
        state.fetchedAt   = Date().addingTimeInterval(-30)
        #expect(state.cacheAgeText == "just now")
    }

    @Test @MainActor func oneMinAgo() {
        let state = AppState()
        state.isFromCache = true
        state.fetchedAt   = Date().addingTimeInterval(-61)
        #expect(state.cacheAgeText == "1 min ago")
    }

    @Test @MainActor func multipleMinutesAgo() {
        let state = AppState()
        state.isFromCache = true
        state.fetchedAt   = Date().addingTimeInterval(-5 * 60)
        #expect(state.cacheAgeText == "5 mins ago")
    }

    @Test @MainActor func hoursAgo() {
        let state = AppState()
        state.isFromCache = true
        state.fetchedAt   = Date().addingTimeInterval(-2 * 3600)
        #expect(state.cacheAgeText == "2h ago")
    }
}

// MARK: - Credentials decoding

struct CredentialsDecodeTests {
    @Test @MainActor func decode_readsTokenAndExpiry() throws {
        let json = """
        {"claudeAiOauth":{"accessToken":"acc","refreshToken":"ref","expiresAt":1700000000000,"subscriptionType":"pro"}}
        """.data(using: .utf8)!
        let creds = try JSONDecoder().decode(ClaudeKeychainWrapper.self, from: json).claudeAiOauth.toCredentials()
        #expect(creds.accessToken == "acc")
        #expect(creds.expiresAt == Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// Nothing reads the refresh token any more, so its absence (or a missing
    /// expiry) must not break auth.
    @Test @MainActor func decode_withoutRefreshTokenOrExpiry() throws {
        let json = Data(#"{"claudeAiOauth":{"accessToken":"acc"}}"#.utf8)
        let creds = try JSONDecoder().decode(ClaudeKeychainWrapper.self, from: json).claudeAiOauth.toCredentials()
        #expect(creds.accessToken == "acc")
        #expect(creds.expiresAt == nil)
    }
}

// MARK: - Reading Claude Code's item through security(1)

/// What `security find-generic-password -w` prints, captured from the real
/// tool: the value plus a newline, or — when any byte isn't printable ASCII —
/// the whole value as lowercase hex (SecurityTool's keychain_find.c).
struct SecurityOutputDecodeTests {

    @Test @MainActor func printableValue_isReturnedWithoutTrailingNewline() throws {
        let printed = Data(#"{"a":"x"}"#.utf8) + [0x0a]
        #expect(try KeychainService.decodeSecurityOutput(printed) == Data(#"{"a":"x"}"#.utf8))
    }

    @Test @MainActor func nonPrintableValue_isHexDecoded() throws {
        let printed = Data("7b2261223a22c3a9227d\n".utf8)
        #expect(try KeychainService.decodeSecurityOutput(printed) == Data(#"{"a":"é"}"#.utf8))
    }

    @Test @MainActor func emptyOutput_throws() {
        #expect(throws: KeychainError.self) {
            try KeychainService.decodeSecurityOutput(Data("\n".utf8))
        }
    }

    @Test @MainActor func unrecognisedOutput_throws() {
        #expect(throws: KeychainError.self) {
            try KeychainService.decodeSecurityOutput(Data("not a keychain value\n".utf8))
        }
    }
}

/// Round-trips through the real /usr/bin/security against a throwaway
/// keychain, so the login keychain is never touched.
struct SecurityToolReadTests {

    @Test @MainActor func readsStoredValue() async throws {
        let keychain = try ThrowawayKeychain()
        defer { keychain.remove() }
        try keychain.addGenericPassword(service: "svc", account: "acct", value: #"{"a":"é"}"#)

        let data = try await KeychainService.readItem(service: "svc", account: "acct", keychain: keychain.path)

        #expect(data == Data(#"{"a":"é"}"#.utf8))
    }

    @Test @MainActor func missingItem_throwsItemNotFound() async throws {
        let keychain = try ThrowawayKeychain()
        defer { keychain.remove() }

        let error = await #expect(throws: KeychainError.self) {
            try await KeychainService.readItem(service: "svc", account: "acct", keychain: keychain.path)
        }
        guard case .itemNotFound? = error else {
            Issue.record("expected .itemNotFound, got \(String(describing: error))")
            return
        }
    }

    /// The read used to block the main thread (up to its 5 s timeout) while
    /// security(1) ran. It must leave the main actor free meanwhile.
    @Test @MainActor func read_letsTheMainActorRunMeanwhile() async throws {
        let keychain = try ThrowawayKeychain()
        defer { keychain.remove() }
        try keychain.addGenericPassword(service: "svc", account: "acct", value: "{}")

        @MainActor final class Order { var events: [String] = [] }
        let order = Order()
        let other = Task { @MainActor in order.events.append("main") }
        _ = try await KeychainService.readItem(service: "svc", account: "acct", keychain: keychain.path)
        order.events.append("read")
        await other.value

        #expect(order.events == ["main", "read"])
    }
}

// MARK: - LogFile

struct LogFileTests {

    @Test @MainActor func append_writesTimestampedLinesInOrder() {
        let url = temporaryLogURL(); defer { try? FileManager.default.removeItem(at: url) }
        let log = LogFile(url: url)

        log.append("first", at: Date(timeIntervalSince1970: 0))
        log.append("second", at: Date(timeIntervalSince1970: 61))

        #expect(log.lines() == ["1970-01-01T00:00:00Z first", "1970-01-01T00:01:01Z second"])
    }

    @Test @MainActor func missingFile_hasNoLines() {
        #expect(LogFile(url: temporaryLogURL()).lines().isEmpty)
    }

    @Test @MainActor func pastTheSizeCap_keepsOnlyTheNewestLines() {
        let url = temporaryLogURL(); defer { try? FileManager.default.removeItem(at: url) }
        // Each line is 27 bytes, so the 4th append crosses 100 bytes and trims to 2.
        let log = LogFile(url: url, maxBytes: 100, keepLines: 2)

        for n in 1...4 { log.append("line\(n)", at: Date(timeIntervalSince1970: 0)) }

        #expect(log.lines() == ["1970-01-01T00:00:00Z line3", "1970-01-01T00:00:00Z line4"])
    }

    private func temporaryLogURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeUsageTests-\(UUID().uuidString).log")
    }
}

// MARK: - LifecycleLog

struct LifecycleLogTests {

    @Test @MainActor func cleanExit_isNotReported() {
        let lines = ["T launch pid=100 path=/Applications/Claude Usage.app",
                     "T exit pid=100 quit from the app"]
        #expect(LifecycleLog.runWithoutExit(in: lines, isRunning: { _ in false }) == nil)
    }

    @Test @MainActor func lastLaunchWithoutExit_isReported() {
        let lines = ["T launch pid=100 path=/Applications/Claude Usage.app",
                     "T exit pid=100 quit from the app",
                     "T launch pid=200 path=/Applications/Claude Usage.app"]
        #expect(LifecycleLog.runWithoutExit(in: lines, isRunning: { _ in false }) == 200)
    }

    @Test @MainActor func stillRunningInstance_isNotReported() {
        let lines = ["T launch pid=200 path=/Applications/Claude Usage.app"]
        #expect(LifecycleLog.runWithoutExit(in: lines, isRunning: { $0 == 200 }) == nil)
    }

    @Test @MainActor func emptyLog_reportsNothing() {
        #expect(LifecycleLog.runWithoutExit(in: [], isRunning: { _ in false }) == nil)
    }

    @Test @MainActor func noAppleEvent_isAQuitFromTheApp() {
        #expect(LifecycleLog.quitReason(for: nil, senderPID: nil, appName: { _ in nil }) == "quit from the app")
    }

    @Test @MainActor func quitEventFromAnotherProcess_namesTheSender() {
        let reason = LifecycleLog.quitReason(for: quitEvent(), senderPID: 812,
                                             appName: { $0 == 812 ? "Activity Monitor" : nil })

        #expect(reason == "quit requested by Activity Monitor (pid 812)")
    }

    @Test @MainActor func quitEventFromLoginWindow_givesTheReason() {
        let cases: [(code: OSType, reason: String)] = [
            (kAELogOut, "logout"), (kAEReallyLogOut, "logout"),
            (kAERestart, "restart"), (kAEShowRestartDialog, "restart"),
            (kAEShutDown, "shutdown"), (kAEShowShutdownDialog, "shutdown"),
        ]
        for (code, reason) in cases {
            let event = quitEvent()
            event.setAttribute(NSAppleEventDescriptor(enumCode: code), forKeyword: AEKeyword(kAEQuitReason))
            // loginwindow is the sender here, but the reason wins.
            #expect(LifecycleLog.quitReason(for: event, senderPID: 400, appName: { _ in "loginwindow" }) == reason)
        }
    }

    private func quitEvent() -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
                               targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                               transactionID: AETransactionID(kAnyTransactionID))
    }
}

// MARK: - UsageChartView

/// The popover redraws every second. Swift Charts keeps the views it makes for
/// every axis value it has shown, so axis values that follow the clock grew
/// memory until SwiftUI aborted.
struct UsageChartViewTests {

    private let now = Date(timeIntervalSinceReferenceDate: 812_345_678)

    @Test @MainActor func lastHour_scaleAndTicks_dontFollowTheClock() {
        let earlier = chart(hours: 1, now: now)
        let later   = chart(hours: 1, now: now.addingTimeInterval(1))

        #expect(earlier.xDomain == later.xDomain)
        #expect(earlier.hourTicks == later.hourTicks)
    }

    @Test @MainActor func lastHour_drawsPointsByTheirAge() {
        let c = chart(hours: 1, now: now)

        #expect(c.xDomain.upperBound.timeIntervalSince(c.plotted(now.addingTimeInterval(-600))) == 600)
        #expect(c.hourTicks.map { c.xDomain.upperBound.timeIntervalSince($0) } == [0, 900, 1800, 2700, 3600])
    }

    @Test @MainActor func longerWindows_stayOnTheClock() {
        let c = chart(hours: 5, now: now)

        #expect(c.xDomain == now.addingTimeInterval(-5 * 3600)...now)
        #expect(c.plotted(now) == now)
    }

    private func chart(hours: Double, now: Date) -> UsageChartView {
        UsageChartView(data: [(timestamp: now, pct: 10, segment: now)],
                       domainStart: now.addingTimeInterval(-hours * 3600), domainEnd: now,
                       accentColor: .green, height: 60, windowHours: hours, compact: hours <= 1)
    }
}

// MARK: - PopoverClock

/// The popover's once-a-second clock must only run while it is on screen:
/// closed, it re-rendered every chart each second (~3% CPU around the clock).
struct PopoverClockTests {

    @Test @MainActor func startsStopped() {
        #expect(!PopoverClock().isRunning)
    }

    @Test @MainActor func start_refreshesNow() {
        let clock = PopoverClock()
        let before = Date()
        clock.start()
        defer { clock.stop() }
        #expect(clock.isRunning)
        #expect(clock.now >= before)
    }

    @Test @MainActor func stop_stopsTicking() {
        let clock = PopoverClock()
        clock.start()
        clock.stop()
        #expect(!clock.isRunning)
    }
}

// MARK: - PollingManager

struct PollingManagerTests {

    /// A refresh that finishes after sleep (or quit) stopped polling must not
    /// bring the timer back.
    @Test @MainActor func stop_thenUpdateInterval_staysStopped() {
        let p = PollingManager()
        p.start()
        p.stop()
        p.updateInterval(120)
        #expect(!p.isRunning)
        #expect(!p.hasScheduledTimer)
        #expect(p.interval == 120)
    }

    @Test @MainActor func retry_whenStopped_isIgnored() {
        let p = PollingManager()
        p.scheduleRetry(after: 10)
        #expect(!p.hasPendingRetry)
    }

    @Test @MainActor func stop_cancelsPendingRetry() {
        let p = PollingManager()
        p.start()
        p.scheduleRetry(after: 10)
        #expect(p.hasPendingRetry)
        p.stop()
        #expect(!p.hasPendingRetry)
    }

    @Test @MainActor func updateInterval_clamps() {
        let p = PollingManager()
        p.updateInterval(10)
        #expect(p.interval == 30)
        p.updateInterval(900)
        #expect(p.interval == 300)
    }
}

// MARK: - APIError

struct APIErrorTests {

    /// Only failures that a retry a few seconds later could fix.
    @Test @MainActor func transientErrors() {
        #expect(APIError.networkError(URLError(.notConnectedToInternet)).isTransient)
        #expect(APIError.httpError(0).isTransient)
        #expect(APIError.httpError(503).isTransient)
        #expect(!APIError.httpError(404).isTransient)
        #expect(!APIError.invalidCredentials.isTransient)
        #expect(!APIError.decodingError(URLError(.cannotDecodeContentData)).isTransient)
    }
}

// MARK: - Rate-limit backoff

/// A 429 used to set the poll interval to Retry-After (default 60 s), which at
/// low usage made the app poll five times faster while rate limited.
struct RateLimitBackoffTests {

    @Test @MainActor func neverShorterThanTheNormalInterval() {
        #expect(AppState.rateLimitBackoff(retryAfter: 60, normalInterval: 300, consecutive: 1) == 300)
    }

    @Test @MainActor func honoursALongerRetryAfter() {
        #expect(AppState.rateLimitBackoff(retryAfter: 600, normalInterval: 300, consecutive: 1) == 600)
    }

    @Test @MainActor func doublesOnRepeated429s() {
        #expect(AppState.rateLimitBackoff(retryAfter: 60, normalInterval: 300, consecutive: 2) == 600)
        #expect(AppState.rateLimitBackoff(retryAfter: 60, normalInterval: 300, consecutive: 3) == 1200)
    }

    @Test @MainActor func isCappedAtHalfAnHour() {
        #expect(AppState.rateLimitBackoff(retryAfter: 60, normalInterval: 300, consecutive: 10) == 1800)
    }
}

// MARK: - Stale data and reset windows

struct UsageWindowAsOfTests {

    private let now = Date(timeIntervalSinceReferenceDate: 812_345_678)

    @Test @MainActor func beforeReset_isUnchanged() {
        let w = UsageWindow(utilization: 87, resetsAt: now.addingTimeInterval(60))
        #expect(w.asOf(now).utilization == 87)
    }

    /// After its reset a window is certainly near zero, whatever we last fetched.
    @Test @MainActor func afterReset_readsZero() {
        let reset = now.addingTimeInterval(-60)
        let w = UsageWindow(utilization: 87, resetsAt: reset).asOf(now)
        #expect(w.utilization == 0)
        #expect(w.resetsAt == reset)
    }

    @Test @MainActor func noResetTime_isUnchanged() {
        #expect(UsageWindow(utilization: 87, resetsAt: nil).asOf(now).utilization == 87)
    }
}

/// The menu bar used to show the last numbers in full colour however old
/// they were, and a 5-hour window long after its reset.
struct StalenessTests {

    private let now = Date()

    @MainActor private func state(fiveHour: UsageWindow, fetchedAgo: TimeInterval) -> AppState {
        let s = AppState()
        s.usageResponse = UsageResponse(fiveHour: fiveHour,
                                        sevenDay: UsageWindow(utilization: 40, resetsAt: now.addingTimeInterval(86400)),
                                        sevenDayOpus: nil)
        s.fetchedAt = now.addingTimeInterval(-fetchedAgo)
        s.isFromCache = false
        s.rateLimitedUntil = nil
        return s
    }

    private var live: UsageWindow { UsageWindow(utilization: 87, resetsAt: now.addingTimeInterval(3600)) }

    @Test @MainActor func freshData_isNotStale() {
        #expect(!state(fiveHour: live, fetchedAgo: 60).isStale(at: now))
    }

    @Test @MainActor func twelveMinutesOld_isStale() {
        #expect(state(fiveHour: live, fetchedAgo: 12 * 60).isStale(at: now))
    }

    @Test @MainActor func noData_isNotStale() {
        let s = AppState()
        s.usageResponse = nil
        s.fetchedAt = nil
        #expect(!s.isStale(at: now))
    }

    @Test @MainActor func staleMenuBar_isGrey() {
        let title = state(fiveHour: live, fetchedAgo: 3600).menuBarAttributedTitle(at: now)
        var colors: [NSColor] = []
        title.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: title.length)) { value, _, _ in
            if let c = value as? NSColor { colors.append(c) }
        }
        #expect(!colors.isEmpty)
        #expect(colors.allSatisfy { $0 == NSColor.secondaryLabelColor })
    }

    @Test @MainActor func resetWindow_readsZeroInMenuBar() {
        let reset = UsageWindow(utilization: 87, resetsAt: now.addingTimeInterval(-3600))
        #expect(state(fiveHour: reset, fetchedAgo: 60).menuBarAttributedTitle(at: now).string == "0% · 40%")
    }

    @Test @MainActor func statusLine_warnsWhenStale() {
        let line = state(fiveHour: live, fetchedAgo: 47 * 60).statusLine(at: now)
        #expect(line?.isWarning == true)
        #expect(line?.text.hasPrefix("Updated") == true)
    }
}

// MARK: - Token expiry

/// The app refused to send a token in its last 5 minutes, and called an
/// expired one "invalid" and said to log in again; running claude fixes it.
struct CredentialsExpiryTests {

    private let now = Date(timeIntervalSinceReferenceDate: 812_345_678)

    private func creds(token: String = "t", expiresIn: TimeInterval?) -> OAuthCredentials {
        OAuthCredentials(accessToken: token, expiresAt: expiresIn.map { now.addingTimeInterval($0) })
    }

    @Test @MainActor func tokenInItsLastMinutes_isUsableButReread() {
        let c = creds(expiresIn: 120)
        #expect(!c.isExpired(at: now))
        #expect(c.needsReread(at: now))
    }

    @Test @MainActor func freshToken_isNotReread() {
        #expect(!creds(expiresIn: 3600).needsReread(at: now))
    }

    @Test @MainActor func pastExpiry_isExpired() {
        #expect(creds(expiresIn: -1).isExpired(at: now))
    }

    @Test @MainActor func noExpiry_isNeverExpired() {
        let c = creds(expiresIn: nil)
        #expect(!c.isExpired(at: now))
        #expect(!c.needsReread(at: now))
    }

    @Test @MainActor func emptyToken_isExpired() {
        #expect(creds(token: "", expiresIn: 3600).isExpired(at: now))
    }
}

struct APIErrorMessageTests {

    @Test @MainActor func tokenExpired_saysToRunClaude() {
        #expect(APIError.tokenExpired.errorDescription?.contains("Run claude") == true)
    }

    @Test @MainActor func invalidCredentials_doesNotSayExpired() {
        #expect(APIError.invalidCredentials.errorDescription?.contains("expired") == false)
    }
}

// MARK: - Hover label

struct HoverLabelTests {
    @Test @MainActor func showsOneDecimalWhenNeeded() {
        #expect(UsageChartView.hoverLabel(31.3) == "31.3%")
        #expect(UsageChartView.hoverLabel(32) == "32%")
        #expect(UsageChartView.hoverLabel(31.96) == "32%")
    }
}

// MARK: - Chart gaps

/// Lines used to bridge hours with no data (sleep), drawing usage that never
/// happened. A run breaks where samples are more than 15 minutes apart.
struct ChartGapsTests {

    private func dates(_ ts: [TimeInterval]) -> [Date] { ts.map { Date(timeIntervalSinceReferenceDate: $0) } }

    @Test @MainActor func runsBreakAfterLongGaps() {
        #expect(ChartGaps.runKeys(dates([0, 300, 600, 2400, 2700]))
                == [.distantPast, .distantPast, .distantPast] + dates([2400, 2400]))
    }

    @Test @MainActor func gapOfExactlyThreshold_doesNotBreak() {
        #expect(ChartGaps.runKeys(dates([0, 900])) == [.distantPast, .distantPast])
    }

    /// The history drops its oldest point on every poll. Keyed by its first
    /// timestamp, the oldest run would get a new series key each time.
    @Test @MainActor func oldestRunKey_survivesPruning() {
        let all    = ChartGaps.runKeys(dates([0, 300, 600, 3000, 3300]))
        let pruned = ChartGaps.runKeys(dates([300, 600, 3000, 3300]))
        #expect(Array(all.dropFirst()) == pruned)
    }
}

// MARK: - Usage over the last hour

/// The Last Hour card's headline repeated the 5-hour window's total. It now
/// shows how much of that limit the last hour used.
struct UsageDeltaTests {

    @Test @MainActor func steadyClimb() {
        #expect(UsageDelta.consumed([10, 12, 15]) == 5)
    }

    /// A fall is a reset: what's counted after it is new usage.
    @Test @MainActor func acrossAReset() {
        #expect(UsageDelta.consumed([90, 95, 2, 4]) == 9)
    }

    @Test @MainActor func flat() {
        #expect(UsageDelta.consumed([7, 7]) == 0)
    }

    @Test @MainActor func empty() {
        #expect(UsageDelta.consumed([]) == 0)
    }

    /// A small fall (a whole number followed by the precise value, or a
    /// server correction) is not a reset and adds nothing.
    @Test @MainActor func smallDip_isNotAReset() {
        #expect(abs(UsageDelta.consumed([42, 41.2, 41.5]) - 0.3) < 1e-9)
    }
}

// MARK: - Threshold notifications

/// Notifications used to repeat after every relaunch, arrive three at once,
/// and stay silent for the 7-day window once the 5-hour one had fired.
struct NotificationLedgerTests {

    private let reset = Date(timeIntervalSinceReferenceDate: 812_345_678)
    private let all = [75, 90, 95]

    private func fiveHour(_ pct: Int, resetsAt: Date?) -> WindowReading {
        WindowReading(id: "five_hour", name: "5-hour", percent: pct, resetsAt: resetsAt)
    }

    private func sevenDay(_ pct: Int) -> WindowReading {
        WindowReading(id: "seven_day", name: "7-day", percent: pct, resetsAt: reset.addingTimeInterval(4 * 86400))
    }

    @Test @MainActor func firstCrossing_alertsOnlyTheHighest() {
        var ledger = NotificationLedger()
        #expect(ledger.alerts(for: [fiveHour(96, resetsAt: reset)], enabled: all)
                == [ThresholdAlert(windowName: "5-hour", threshold: 95, percent: 96)])
    }

    @Test @MainActor func sameWindow_doesNotRepeat() {
        var ledger = NotificationLedger()
        _ = ledger.alerts(for: [fiveHour(80, resetsAt: reset)], enabled: all)
        #expect(ledger.alerts(for: [fiveHour(82, resetsAt: reset)], enabled: all).isEmpty)
    }

    @Test @MainActor func higherThreshold_inSameWindow_alerts() {
        var ledger = NotificationLedger()
        _ = ledger.alerts(for: [fiveHour(80, resetsAt: reset)], enabled: all)
        #expect(ledger.alerts(for: [fiveHour(91, resetsAt: reset)], enabled: all).map(\.threshold) == [90])
    }

    @Test @MainActor func newWindow_rearms() {
        var ledger = NotificationLedger()
        _ = ledger.alerts(for: [fiveHour(80, resetsAt: reset)], enabled: all)
        let next = reset.addingTimeInterval(5 * 3600)
        #expect(ledger.alerts(for: [fiveHour(80, resetsAt: next)], enabled: all).map(\.threshold) == [75])
    }

    /// The live API's resets_at moves by a fraction of a second between polls.
    @Test @MainActor func resetJitter_isSameWindow() {
        var ledger = NotificationLedger()
        _ = ledger.alerts(for: [fiveHour(80, resetsAt: reset)], enabled: all)
        #expect(ledger.alerts(for: [fiveHour(80, resetsAt: reset.addingTimeInterval(0.7))], enabled: all).isEmpty)
    }

    @Test @MainActor func windowsAreIndependent() {
        var ledger = NotificationLedger()
        _ = ledger.alerts(for: [fiveHour(80, resetsAt: reset), sevenDay(40)], enabled: all)
        #expect(ledger.alerts(for: [fiveHour(80, resetsAt: reset), sevenDay(76)], enabled: all)
                == [ThresholdAlert(windowName: "7-day", threshold: 75, percent: 76)])
    }

    @Test @MainActor func disabledThreshold_isIgnored() {
        var ledger = NotificationLedger()
        #expect(ledger.alerts(for: [fiveHour(80, resetsAt: reset)], enabled: [90, 95]).isEmpty)
    }

    /// Persisted, so a relaunch doesn't announce the same crossing again.
    @Test @MainActor func ledger_roundTripsThroughJSON() throws {
        var ledger = NotificationLedger()
        _ = ledger.alerts(for: [fiveHour(80, resetsAt: reset)], enabled: all)
        var restored = try JSONDecoder().decode(NotificationLedger.self, from: JSONEncoder().encode(ledger))
        #expect(restored == ledger)
        #expect(restored.alerts(for: [fiveHour(80, resetsAt: reset)], enabled: all).isEmpty)
    }
}

// MARK: - Shared history file

/// Two copies of the app (an Xcode build beside the installed one) each
/// rewrote the whole history file from memory, dropping the other's points.
struct HistoryServiceTests {

    private let response = UsageResponse(fiveHour: UsageWindow(utilization: 10, resetsAt: nil),
                                         sevenDay: nil, sevenDayOpus: nil)

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeUsageTests-\(UUID().uuidString).json")
    }

    @Test @MainActor func twoInstances_keepBothPoints() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url) }
        let a = HistoryService(fileURL: url)
        let b = HistoryService(fileURL: url)
        a.append(from: response)
        b.append(from: response)
        #expect(HistoryService(fileURL: url).points.count == 2)
    }

    /// append re-reads the file (another copy may have written it), so the
    /// decode must be cheap: it used to take ~2 s for a week at 2-minute polls,
    /// on the main thread, on every poll.
    @Test @MainActor func loadingAWeekAtTwoMinutePolls_isFast() throws {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url) }
        let start = Date().addingTimeInterval(-7 * 86400 + 600)
        let points = (0..<5040).map { i in
            UsageDataPoint(id: UUID(), timestamp: start.addingTimeInterval(Double(i) * 120),
                           fiveHourPct: 10, sevenDayPct: 20, sevenDayOpusPct: nil,
                           surfaceShares: ["claude_code": 60, "chat": 40])
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(points).write(to: url)

        let began = Date()
        let loaded = HistoryService(fileURL: url)
        #expect(loaded.points.count == 5040)
        #expect(Date().timeIntervalSince(began) < 0.5)
    }

    @Test @MainActor func append_keepsTimeOrder() {
        let url = temporaryURL(); defer { try? FileManager.default.removeItem(at: url) }
        let a = HistoryService(fileURL: url)
        let b = HistoryService(fileURL: url)
        a.append(from: response)
        b.append(from: response)
        #expect(b.points.count == 2)
        #expect(b.points.map(\.timestamp) == b.points.map(\.timestamp).sorted())
    }
}

// MARK: - Refresh failure paths

struct RefreshFailureTests {

    /// A 429 left the next try to the regular timer, whose tick usually
    /// landed just before the wait ended and was dropped: a whole extra
    /// interval after the countdown reached zero.
    @Test @MainActor func rateLimit_retriesAtTheDeadline() async throws {
        let s = AppState(fetch: { throw APIError.rateLimited(retryAfter: 60) })
        s.polling.onTick = nil
        s.startPolling()
        defer { s.polling.stop() }
        await s.refresh()
        let until = try #require(s.rateLimitedUntil)
        let fire = try #require(s.polling.pendingRetryFireDate)
        #expect(fire >= until)
        #expect(fire.timeIntervalSince(until) < 1)
    }

    /// Failures before sleep used up the quick retries meant for wake.
    @Test @MainActor func restart_rearmsQuickRetries() async {
        let s = AppState(fetch: { throw APIError.networkError(URLError(.notConnectedToInternet)) })
        s.polling.onTick = nil
        s.startPolling()
        defer { s.polling.stop() }
        for _ in 0..<3 { await s.refresh() }
        s.polling.cancelRetry()   // as if the last retry had fired
        await s.refresh()
        #expect(!s.polling.hasPendingRetry)
        s.polling.stop()
        s.startPolling()          // wake
        await s.refresh()
        #expect(s.polling.hasPendingRetry)
    }

    /// The Settings override wasn't applied until the first successful fetch.
    @Test @MainActor func startPolling_appliesTheNormalInterval() {
        let s = AppState(fetch: { throw APIError.httpError(0) })
        s.polling.onTick = nil
        s.usageResponse = UsageResponse(fiveHour: UsageWindow(utilization: 95, resetsAt: nil),
                                        sevenDay: nil, sevenDayOpus: nil)
        s.startPolling()
        defer { s.polling.stop() }
        #expect(s.polling.interval == s.normalPollInterval)
    }
}

/// Unit tests run inside the app; it must recognise that and not poll.
struct TestHostTests {
    @Test @MainActor func unitTestHost_isDetected() {
        #expect(AppDelegate.isUnitTestHost)
    }
}

/// A keychain file that exists for one test. `security create-keychain` makes
/// a legacy keychain without partition lists, which is all these tests need:
/// they check how we drive security(1), not how macOS guards the item.
private struct ThrowawayKeychain {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("ClaudeUsageTests-\(UUID().uuidString).keychain-db").path

    init() throws {
        try Self.security("create-keychain", "-p", "test", path)
    }

    /// Stores `value` hex-encoded with `-X`, as Claude Code does. Passing it with
    /// `-w` would not be byte-exact: Process hands arguments over in file-system
    /// representation, which decomposes "é" into "e" + a combining accent.
    func addGenericPassword(service: String, account: String, value: String) throws {
        let hex = value.utf8.map { String(format: "%02x", $0) }.joined()
        try Self.security("add-generic-password", "-s", service, "-a", account, "-X", hex, path)
    }

    func remove() {
        try? Self.security("delete-keychain", path)
    }

    private struct SecurityFailed: Error { let arguments: [String]; let status: Int32 }

    private static func security(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)   // not waitUntilExit(): it spins the run loop
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        exited.wait()
        guard process.terminationStatus == 0 else {
            throw SecurityFailed(arguments: arguments, status: process.terminationStatus)
        }
    }
}
