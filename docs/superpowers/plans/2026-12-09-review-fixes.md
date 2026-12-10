# Architecture Review Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix findings F1–F13 from the 2026-12-09 architecture review.

**Architecture:** Each finding gets the smallest root-cause fix in the file that owns it, with logic pulled into small pure functions or types so it can be unit-tested (the refresh/polling/notification state machine had no tests). No restructuring beyond what a fix needs.

**Tech Stack:** Swift 5 mode, SwiftUI + AppKit, Swift Charts, Swift Testing, Xcode project, `make test`.

**Spec:** The review artifact, https://claude.ai/artifact/FNyMnDdWi3gP8KcTjfoL7s (findings F1–F13, each with file:line, evidence and the agreed fix).

## Global Constraints

- Deployment target macOS 26.2; `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`; no SPM dependencies.
- Keychain reads stay on `/usr/bin/security` (see tasks/lessons.md). Don't switch to `SecItemCopyMatching`.
- Anything the popover passes to Swift Charts as an axis value, identity or series key must not change with the clock (tasks/lessons.md).
- Tests: `make test` (builds its own non-hardened copy).
- Commits go straight to `main`, one per task, no co-author or session lines.

## Review Focus

1. `resets_at` jitters by a fraction of a second between polls (live API: `07:00:00.665421`). Notifications must treat that as the same window: `resetJitter_isSameWindow` in Task 10.
2. Opening the popover after hours closed must show the current time at once, not the clock from when it last closed: `start_refreshesNow` in Task 1.
3. The Mac sleeping while a refresh is in flight must leave polling stopped: `stop_thenUpdateInterval_staysStopped` in Task 2.
4. Cache and history files written by the current build (no `utilization_precise`, no segments) must still load: `cacheWithoutPrecise_decodes` in Task 7 (history is covered by the existing `legacyHistoryJSON_decodes`).
5. A token in its last 5 minutes while the CLI is idle must still be sent: `tokenInItsLastMinutes_isUsableButReread` in Task 5.

---

### Task 1: Tick the popover clock only while it is shown (F1)

**Files:**
- Create: `Sources/UI/PopoverClock.swift`
- Modify: `Sources/UI/PopoverView.swift:8–13, :31`, `Sources/UI/StatusItemController.swift`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Produces: `@MainActor final class PopoverClock: ObservableObject { @Published private(set) var now: Date; var isRunning: Bool { get }; func start(); func stop() }`

- [x] **Step 1: Write the failing tests** in `PopoverClockTests`: `startsStopped` (`!PopoverClock().isRunning`); `start_refreshesNow` (set before = Date(), start, `#expect(clock.isRunning && clock.now >= before)`); `stop_stopsTicking` (start, stop, `!isRunning`).
- [x] **Step 2: Run `make test`**, expect a compile failure: PopoverClock is undefined.
- [x] **Step 3: Implement.** `start()` sets `now = Date()` and schedules a 1 s repeating Timer in `.common` mode with 0.1 s tolerance; `stop()` invalidates it. StatusItemController owns one clock, injects it with `.environmentObject`, calls `start()` in `popoverWillShow` and `stop()` in `popoverDidClose`. PopoverView drops its own `Timer.publish` and `@State now` and reads `clock.now`.
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Tick the popover clock only while the popover is shown".

### Task 2: Give the poller a stopped state and quick retries (F6, F10)

**Files:**
- Modify: `Sources/Managers/PollingManager.swift`, `Sources/App/AppDelegate.swift:57–68`, `Sources/Managers/AppState.swift`, `Sources/Services/APIService.swift` (APIError)
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Produces: `PollingManager.isRunning: Bool`, `.interval: TimeInterval` (read-only, was private `currentInterval`), `.hasScheduledTimer: Bool`, `.hasPendingRetry: Bool`, `func scheduleRetry(after: TimeInterval)`, `func cancelRetry()`. `APIError.isTransient: Bool`. `AppState.normalPollInterval: TimeInterval` (override if > 0, else the level's interval). `AppState.retryDelays: [TimeInterval] = [10, 30, 60]`.

- [x] **Step 1: Write the failing tests.** `PollingManagerTests`: `stop_thenUpdateInterval_staysStopped` (start, stop, updateInterval(120), `!hasScheduledTimer && interval == 120`); `retry_whenStopped_isIgnored`; `stop_cancelsPendingRetry`; `updateInterval_clamps` (10 → 30, 900 → 300). `APIErrorTests.transientErrors`: networkError and httpError(0), (503) are transient; httpError(404), invalidCredentials, decodingError are not.
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** `updateInterval` stores the clamped value and reschedules only while running. `scheduleRetry` is a one-shot timer that calls `onTick`, ignored when stopped; `start` and `stop` cancel it. AppState: on success reset `transientFailures` and `cancelRetry()`; on a transient error schedule `retryDelays[n-1]` for the first 3 consecutive failures. AppState subscribes to `settings.$pollIntervalOverride` (use the emitted value: `@Published` fires before the property changes) and applies it at once. AppDelegate keeps the wake start in a `DispatchWorkItem`, cancelled on sleep and on the next wake.
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Keep a stopped poller stopped; retry quickly after transient failures".

### Task 3: Back off on 429 instead of speeding up (F2)

**Files:**
- Modify: `Sources/Managers/AppState.swift:113–118`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Consumes: `AppState.normalPollInterval` (Task 2).
- Produces: `static func rateLimitBackoff(retryAfter: TimeInterval, normalInterval: TimeInterval, consecutive: Int) -> TimeInterval` = min(1800, max(retryAfter, normalInterval) × 2^(consecutive−1)).

- [x] **Step 1: Write the failing tests** in `RateLimitBackoffTests`: `(60, 300, 1) == 300`; `(600, 300, 1) == 600`; `(60, 300, 2) == 600`; `(60, 300, 3) == 1200`; `(60, 300, 10) == 1800`.
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** Count consecutive 429s (reset on success) and use the result for `rateLimitedUntil` and `polling.updateInterval`.
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Back off on 429 instead of polling faster".

### Task 4: Show old numbers as old, and reset windows as zero (F3)

**Files:**
- Modify: `Sources/Models/UsageData.swift` (UsageWindow), `Sources/Managers/AppState.swift:127–220`, `Sources/UI/StatusItemController.swift`, `Sources/UI/PopoverView.swift`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Consumes: `PollingManager.interval` (Task 2).
- Produces: `UsageWindow.asOf(_ now: Date) -> UsageWindow` (utilization 0 once `resetsAt <= now`, resetsAt kept). `AppState.staleAfter: TimeInterval` (= 2 × polling.interval + 60). `AppState.isStale(at: Date) -> Bool` (false without data). `AppState.menuBarAttributedTitle(at: Date) -> NSAttributedString`. `AppState.statusLine(at: Date) -> (text: String, isWarning: Bool)?` replaces the computed property.

- [x] **Step 1: Write the failing tests.** `UsageWindowAsOfTests`: `beforeReset_isUnchanged`, `afterReset_readsZero`, `noResetTime_isUnchanged`. `StalenessTests`: `freshData_isNotStale`; `twelveMinutesOld_isStale` (default 300 s interval); `noData_isNotStale`; `staleMenuBar_isGrey` (every run's `.foregroundColor` is `NSColor.secondaryLabelColor`); `resetWindow_readsZeroInMenuBar` (5h 87% reset an hour ago, 7d 40% → string `"0% · 40%"`); `statusLine_warnsWhenStale` (isWarning true, text starts "Updated").
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** Menu bar: windows read through `asOf(now)`; when stale, all text uses `secondaryLabelColor`. `utilizationLevel` uses `asOf(Date())`. Status line: rate limit first; else "Cached · 5 mins ago" or "Updated 47 mins ago" when from cache or stale (warning when stale); else "Updated 3:14 PM". StatusItemController re-evaluates the title on a 60 s timer (10 s tolerance), since reset times and staleness pass without any state change. Popover cards read windows through `asOf(now)`.
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Grey out stale numbers and read reset windows as zero".

### Task 5: Handle an expired token honestly (F4)

**Files:**
- Modify: `Sources/Models/Credentials.swift:9–15`, `Sources/Services/KeychainService.swift:69–72`, `Sources/Services/APIService.swift:48–72, :111–113`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Produces: `OAuthCredentials.isExpired(at: Date = Date()) -> Bool` (empty token or expiresAt ≤ now), `.needsReread(at: Date = Date()) -> Bool` (expired, or ≤ 300 s left). `APIError.tokenExpired`. `isValid` is removed.

- [x] **Step 1: Write the failing tests.** `CredentialsExpiryTests`: `tokenInItsLastMinutes_isUsableButReread` (expires in 120 s → `!isExpired && needsReread`); `pastExpiry_isExpired`; `noExpiry_isNeverExpired`; `emptyToken_isExpired`. `APIErrorMessageTests`: `.tokenExpired` description contains "run claude"; `.invalidCredentials` no longer says "log in to Claude Code again" unconditionally.
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** Memory cache served while `!needsReread()`; APIService throws `.tokenExpired` only when `isExpired()`, otherwise sends. Copy: tokenExpired → "Claude Code's sign-in has expired. Run claude in Terminal to refresh it."; invalidCredentials → "Claude Code's token was rejected. Run claude in Terminal and sign in again if it asks."
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Send tokens until they expire; say how to refresh an expired one".

### Task 6: Read the keychain off the main thread (F5)

**Files:**
- Modify: `Sources/Services/KeychainService.swift`, `Sources/Services/APIService.swift:103–109`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift` (SecurityToolReadTests)

**Interfaces:**
- Produces: `nonisolated static func readItem(service: String, account: String, keychain: String? = nil) async throws -> Data`; `static func loadCredentials() async throws -> OAuthCredentials`.

- [x] **Step 1: Update the tests.** `readsStoredValue` and `missingItem_throwsItemNotFound` become `async` with `try await`. Replace `read_doesNotRunOtherMainRunLoopWork` with `read_letsTheMainActorRunMeanwhile`: enqueue `Task { @MainActor in order.append("main") }`, `await readItem`, append "read", `#expect(order == ["main", "read"])`.
- [x] **Step 2: Run `make test`**, expect a compile failure (readItem is synchronous).
- [x] **Step 3: Implement.** The existing blocking body becomes a private nonisolated `readItemBlocking`, run on `DispatchQueue.global(qos: .userInitiated)` inside `withCheckedThrowingContinuation`. Mark `KeychainError`, `decodeSecurityOutput`, `hexValue` and `securityTimeout` nonisolated. Update the header comment: the main actor is free during the read; `refresh()`'s `isLoading` guard handles re-entry.
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Read Claude Code's keychain item off the main thread".

### Task 7: Decode leniently and keep the precise value (F11)

**Files:**
- Modify: `Sources/Models/Credentials.swift`, `Sources/Models/UsageData.swift`, `Sources/UI/PopoverView.swift` (hover label)
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`, `ClaudeUsageTests/SurfaceUsageTests.swift`

**Interfaces:**
- Produces: `UsageWindow.utilizationPrecise: Double?` (key `utilization_precise`, default nil), `UsageWindow.chartValue: Double` (precise ?? utilization). `UsageChartView.hoverLabel(_ v: Double) -> String` ("31.3%", "32%"). `OAuthCredentials` and `ClaudeOAuthPayload` lose `refreshToken`; `ClaudeOAuthPayload.expiresAt: TimeInterval?`.

- [x] **Step 1: Write the failing tests.** `precise_isKeptForCharts` (utilization 32.0, precise 31.3 → `percent == 32`, `chartValue == 31.3`); `historyPoint_usesPreciseValue`; `malformedOpus_keepsOtherWindows` (`"seven_day_opus": {"utilization": null}` → decodes, opus nil, fiveHour present); `cacheWithoutPrecise_decodes`; `hoverLabel_showsOneDecimalWhenNeeded`. Replace `decode_preservesRefreshToken` with `decode_readsTokenAndExpiry` and add `decode_withoutRefreshTokenOrExpiry` (`{"claudeAiOauth":{"accessToken":"acc"}}`).
- [x] **Step 2: Run `make test`**, expect failures.
- [x] **Step 3: Implement.** Headline, menu bar and notifications keep the API's whole-number `utilization` (it matches claude.ai, which rounds up); history points and charts use `chartValue`; `seven_day_opus` decodes with `try?` like the breakdown.
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Decode leniently, drop the unused refresh token, chart the precise value".

### Task 8: Draw only what happened (F7)

**Files:**
- Modify: `Sources/Models/UsageData.swift` (new `ChartGaps`, `SurfaceSlice.segment`), `Sources/UI/PopoverView.swift` (chartPoints, UsageChartView, SurfaceChartView)
- Test: both test files

**Interfaces:**
- Produces: `enum ChartGaps { static let threshold: TimeInterval = 900; static func runStarts(_ sorted: [Date]) -> [Date] }` (each timestamp's run start; a run breaks when the gap is greater than the threshold). Chart data becomes `[(timestamp: Date, pct: Double, segment: Date)]`. `SurfaceSlice.segment: Int` (bucket index of its run's first point).

- [x] **Step 1: Write the failing tests.** `ChartGapsTests`: `runsBreakAfterLongGaps` ([0, 300, 600, 2400, 2700] → [0, 0, 0, 2400, 2400]); `gapOfExactlyThreshold_doesNotBreak`. `SurfaceStackTests`: `segments_breakAtGaps`; `segmentIDs_dontDependOnSince`. Update the `UsageChartViewTests.chart` helper to the new tuple.
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** Runs are computed over the whole history (never the clock-cut slice) so series keys don't follow the clock; points with no value for the field are left out. Line and area marks get `series: .value("Segment", segment)` and `.monotone`; the stacked chart uses series `"\(segment)-\(key)"`, keeps `foregroundStyle(by: key)`, and uses `.linear` so layers can't cross.
- [x] **Step 4: Run `make test`**, expect PASS; then run `Scripts/screenshots.sh` and check the charts still draw.
- [x] **Step 5: Commit** "Break chart lines at gaps; stop curves overshooting".

### Task 9: Make the Last Hour headline mean the last hour (F8)

**Files:**
- Modify: `Sources/Models/UsageData.swift`, `Sources/UI/PopoverView.swift:96–105, UsageCard`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Produces: `enum UsageDelta { static func consumed(_ values: [Double]) -> Double }` (sum of rises; a fall is a reset, so the new value counts). `UsageCard.headline: String?` (default nil → `"\(window.percent)%"`).

- [x] **Step 1: Write the failing tests** in `UsageDeltaTests`: `[10, 12, 15] → 5`; `[90, 95, 2, 4] → 9`; `[7, 7] → 0`; `[] → 0`.
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** Last Hour headline `"+\(Int(consumed.rounded()))%"`, with help text "Share of the 5-hour limit used in the last hour".
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Show usage over the last hour on the Last Hour card".

### Task 10: Notify once per window and threshold, across relaunches (F9)

**Files:**
- Create: `Sources/Models/NotificationLedger.swift`
- Modify: `Sources/Managers/AppState.swift:48–50, :222–259`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Produces: `struct WindowReading { let id: String; let name: String; let percent: Int; let resetsAt: Date? }`, `struct ThresholdAlert: Equatable { let windowName: String; let threshold: Int; let percent: Int }`, `struct NotificationLedger: Codable, Equatable { mutating func alerts(for: [WindowReading], enabled: [Int]) -> [ThresholdAlert] }`. Same window = both resetsAt nil or less than 1 h apart. Stored in UserDefaults under `notificationLedger`.

- [x] **Step 1: Write the failing tests** in `NotificationLedgerTests`: `firstCrossing_alertsOnlyTheHighest` (96% → one alert, 95); `sameWindow_doesNotRepeat`; `higherThreshold_inSameWindow_alerts` (80 then 91 → 90); `newWindow_rearms` (resetsAt + 5 h); `resetJitter_isSameWindow` (+0.7 s → none); `windowsAreIndependent` (5h fired 75; 7d at 76 → 7-day alert); `disabledThreshold_isIgnored`; `ledger_roundTripsThroughJSON`.
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** AppState loads the ledger at init, builds readings for the 5-hour and 7-day windows, sends one notification per alert (title "Claude 5-hour usage at 90%", body "You've used 92% of your 5-hour limit."), and saves the ledger.
- [x] **Step 4: Run `make test`**, expect PASS.
- [x] **Step 5: Commit** "Notify once per window and threshold, and remember it across launches".

### Task 11: Keep tests and second copies off live state (F12)

**Files:**
- Modify: `Sources/App/AppDelegate.swift:28–55`, `Sources/Services/HistoryService.swift`
- Test: `ClaudeUsageTests/ClaudeUsageTests.swift`

**Interfaces:**
- Produces: `HistoryService.init(fileURL: URL = HistoryService.defaultURL)`; `static let defaultURL: URL`.

- [x] **Step 1: Write the failing tests** in `HistoryServiceTests` (temp file): `twoInstances_keepBothPoints` (a and b open the same file, each appends; a fresh instance reads 2 points); `append_keepsTimeOrder`.
- [x] **Step 2: Run `make test`**, expect a compile failure.
- [x] **Step 3: Implement.** `append` merges disk + memory + new point, unique by id, sorted by timestamp, older than 7 days dropped. AppDelegate skips polling and sleep/wake observers in a unit-test host, with the same XCTest check as lifecycle logging.
- [x] **Step 4: Run `make test`**, expect PASS; then confirm ratelimit_log gained no line during the test run.
- [x] **Step 5: Commit** "Don't poll from the test host; merge history written by other copies".

### Task 12: Bring the docs in line (F13)

**Files:**
- Modify: `AGENTS.md` (single source), `CLAUDE.md` (becomes `@AGENTS.md`), `README.md`, `Sources/Support/DemoCapture.swift` (drop dead `#available` checks)

- [x] **Step 1:** AGENTS.md takes CLAUDE.md's current content, corrected: target macOS 26.2; polling 5 m / 5 m / 3 m / 2 m with quick retries and 429 backoff; staleness and reset handling; Opus window only when the API sends it (null as of Dec 2026); new files (PopoverClock, NotificationLedger); the notification ledger in Data Storage.
- [x] **Step 2:** CLAUDE.md becomes `@AGENTS.md`. README: rate-limit wait and expired-token rows.
- [x] **Step 3:** Remove the `#available(macOS 14…)` guards in DemoCapture; `make test` passes.
- [x] **Step 4: Commit** "Make AGENTS.md the one project doc and correct it".

### Task 13: Verify on the real app and install

- [x] **Step 1:** `make test`, all green.
- [x] **Step 2:** Build Debug, quit the installed copy, run the new build; with the popover closed, `top` CPU ≈ 0% (was 2.8–4.0%). Open the popover once via System Events, close it, re-measure; `vmmap` AttributeGraph count stays flat.
- [x] **Step 3:** `make install`, launch /Applications/Claude Usage.app, confirm a 200 in ratelimit_log and a launch line in lifecycle_log.
- [x] **Step 4:** Write the Review section below; republish the plan artifact.

## Review

**Outcome.** All 13 findings fixed in 12 task commits, plus one commit for the final review's findings; 116 unit tests pass (`make test`). The fixed build is installed in /Applications and running.

**Measured on the installed app.**
- F1: with the popover closed after being opened once, CPU went from 2.8–4.0% on the old build to 0.0% (seven 2-second `top` samples). Open, it uses 2.3–4.7% while the clock ticks. The attribute-graph zone held flat at 18,607 allocations over 75 s closed.
- F12: `ratelimit_log` gained no line during a test run. Before the fix, the test host polled the real API 13 s after the installed app.
- First poll after each reinstall returned 200; lifecycle_log recorded the scripted quits and launches.

**Final review** (fresh reviewer): 0 Critical, 1 Important, 7 Minor groups; all five Review Focus items held. Fixed, each test-first:
- History re-decoded on every poll on the main thread (~2 s for a week at 2-minute polls): one formatter pair, whole seconds first, and no re-read unless another copy wrote the file.
- Last Hour read a small dip (whole number then precise value) as a reset: only a fall to under half counts now.
- After a 429 the retry could slip a whole interval: it now fires exactly when the wait ends.
- Failures before sleep used up the quick retries meant for wake: `startPolling()` re-arms them and applies the normal interval (fixing the Settings override at launch too).
- The oldest chart run's series key changed every poll as old points aged out: that run's key is now fixed.

**Rulings** (full list in the final summary): no new source files (classic Xcode group); demo history sampled every 10 min so it stays one run; measured on the installed copy; ledger re-arms on a fall (needed for null resets_at); AGENTS.md wording on tests and caches.

**Deferred minors:** a failed keychain re-read in a token's last 5 minutes still throws; a one-sample run draws nothing; no demo scenario with a gap; untracked default.profraw left alone.

**Not verified:** gap rendering on screen. Both screen captures (terminal and the app's demo harness) returned wallpaper only, probably a locked or sleeping display; the segmentation logic is unit-tested and continuous charts were checked in a demo capture.
