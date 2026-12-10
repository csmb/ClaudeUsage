# AGENTS.md — ClaudeUsage

macOS menu bar app that shows Claude Code API usage (5-hour and 7-day windows, plus 7-day Opus when the API sends it) with color-coded percentages, time-series charts, countdown timers, and threshold notifications.

This is the project's one doc; CLAUDE.md just imports it.

## Stack

- **Language:** Swift (SwiftUI + AppKit hybrid), Swift 5 mode with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
- **Target:** macOS 26.2, no sandbox
- **UI:** Menu bar popover (LSUIElement — no Dock icon), SwiftUI `Settings` scene for preferences
- **Charts:** Swift Charts (`AreaMark` + `LineMark`)
- **Build:** Xcode project (`ClaudeUsage.xcodeproj`), no SPM dependencies. `Sources/` is a classic group: new files must be added to the project, not just dropped in.

## Architecture

```
Sources/
  App/
    ClaudeUsageApp.swift    — @main entry point, NSApplicationDelegateAdaptor
    AppDelegate.swift       — Lifecycle: sleep/wake (cancellable wake start), polling start/stop, launch/exit logging; no polling in a unit-test host
  Models/
    UsageData.swift         — UsageResponse, UsageWindow, UsageDataPoint, SurfaceStack, ChartGaps, UsageDelta, UtilizationLevel
    Credentials.swift       — OAuthCredentials, ClaudeKeychainWrapper (JSON shape)
    AppSettings.swift       — UserDefaults-backed settings (poll interval, notifications, 7 Day chart mode)
  Services/
    APIService.swift        — GET https://api.anthropic.com/api/oauth/usage (ephemeral URLSession, no redirects)
    KeychainService.swift   — Reads Claude Code's OAuth token by running /usr/bin/security off the main thread (see its header)
    CacheService.swift      — ~/Library/Caches/<bundle>/usage_cache.json (24h TTL)
    HistoryService.swift    — ~/Library/Caches/<bundle>/usage_history.json (rolling 7-day log; merged with disk when another copy has written it)
    LogFile.swift           — Append-only timestamped log in Caches, trimmed past 64 KB (used by both logs below)
    LifecycleLog.swift      — Launch/exit log: who quit the app, SIGTERM, runs that ended without an exit
  Managers/
    AppState.swift          — Central @MainActor ObservableObject: startPolling, refresh (fetch injectable for tests), retries and 429 backoff, staleness, menu-bar text, status line; NotificationLedger
    PollingManager.swift    — Adaptive timer (30s–300s) with a stopped state and one-shot quick retries
  UI/
    StatusItemController.swift — NSStatusItem + NSPopover; PopoverClock; re-evaluates the title every minute
    PopoverView.swift       — Usage cards, charts, countdown timers, refresh button, settings gear
    SettingsView.swift      — Poll interval, notification thresholds
  Support/
    DemoMode.swift, DemoData.swift, DemoCapture.swift — `--demo` screenshot harness (Scripts/screenshots.sh)
Scripts/
  gen_icon.swift            — Icon generator
  screenshots.sh            — Marketing screenshots via --demo
```

## Key Design Decisions

- **Keychain reads go through `/usr/bin/security`, deliberately.** The Claude Code CLI rewrites its item via security(1) on every token refresh, and macOS resets the item's partition list to the writer each time, revoking any "Always Allow" given to this app. `SecItemCopyMatching` therefore re-prompted every ~8h and after every rebuild. Reading via security(1), as the CLI itself does, never prompts and grants no access the item's ACL doesn't already allow. The read runs on a global queue so a stalled tool can't freeze the UI. Don't switch back; see `tasks/lessons.md`.
- **The popover clock runs only while the popover is shown.** The popover's SwiftUI view lives as long as the app; a 1 Hz clock owned by the view re-rendered every chart each second while closed (~3% CPU). `PopoverClock` runs between `popoverWillShow` and `popoverDidClose`.
- **Nothing passed to Swift Charts may follow the clock.** Axis values, identities and series keys must depend only on the data, or Swift Charts keeps views for every value it has seen and memory grows until SwiftUI aborts (`tasks/lessons.md`).
- **Adaptive polling.** low=5m, medium=5m, high=3m, critical=2m; a Settings override applies at once. A stopped poller stays stopped: a refresh finishing after sleep or quit can change the interval but never restarts the timer.
- **Failures.** Network and 5xx failures get quick retries at 10 s, 30 s and 60 s before falling back to the interval; each (re)start of polling, such as wake, re-arms them. A 429 waits the larger of Retry-After and the normal interval, doubling on consecutive 429s up to 30 minutes, and retries exactly when the wait ends.
- **Old numbers look old.** A window past its `resets_at` reads 0%. Data older than two missed polls (2 × interval + 60 s) is drawn grey in the menu bar and flagged with its age in the status line.
- **Color-coded per window.** Each usage window (5h, 7d) is colored independently by its own utilization level, both in the menu bar and in the popover cards.
- **Charts draw only what happened.** Each chart draws a series per unbroken run of samples (at most 15 minutes apart, `ChartGaps`), so sleep shows as a gap. A run's series key is its first timestamp, except the oldest run's, which is fixed: the history drops its oldest point every poll. Total charts use monotone interpolation (no overshoot at reset cliffs); the stacked chart uses linear so layers can't cross.
- **Last Hour card** shows the share of the 5-hour limit used in the last hour (`UsageDelta`), not the window's total.
- **7 Day card: Total / By surface.** By surface stacks `share / sum × sevenDayPct` per surface in 30-minute buckets aligned to absolute time, so chart identities never move with the clock (see `tasks/lessons.md`). Hidden when the API sends no breakdown.
- **Notifications** fire once per window and threshold (the highest newly crossed one only), tracked per window by its reset time in a persisted `NotificationLedger`.
- **Dark/light mode aware.** All accent colors have explicit dark and light variants.
- **Menu bar always shows percentages.** Two color-coded percentages (5h and 7d) separated by a dot.

## Auth Flow

1. User logs into Claude Code CLI (stores OAuth token in macOS keychain under service `"Claude Code-credentials"`)
2. App reads the item via `/usr/bin/security find-generic-password -w` (no prompt), then caches the token in memory
3. Token has `expiresAt` (unix ms). The app re-reads the item when the cached token is within 5 minutes of expiry, or on a 401 (drop cache, re-read, retry once). It sends a token until it has actually expired; an expired one gets "run claude to refresh it", since the CLI refreshes the item only when it runs.
4. API requests use `Authorization: Bearer <token>` + `anthropic-beta: oauth-2025-04-20`

## API

- **Endpoint:** `GET https://api.anthropic.com/api/oauth/usage`
- **Response shape:** `{ five_hour: { utilization, utilization_precise, resets_at }, seven_day: {...}, seven_day_opus: {...} | null, ... }` (many other windows, all null for this account as of Dec 2026)
- **`utilization`** is a whole number the API rounds up (it matches claude.ai): headline, menu bar and notifications use it. **`utilization_precise`** (one decimal) feeds history and charts when present.
- **`seven_day_opus`** has been null for this account since at least Dec 2026; the Opus card appears only when it is sent. It is decoded leniently, so a malformed one can't fail the response.
- **`seven_day_breakdown`** (undocumented, decoded leniently): `rows[]` of `{ key, display_name, percent }`, each surface's share of the current 7-day window (sums to 100). Logged per poll as `surfaceShares` on history points; `percent_of_limit` is ignored (rounded to whole numbers).
- **Error handling:** 401 → re-read and retry once, then "token was rejected"; 429 → backoff above; network/5xx → quick retries; anything else keeps the cached data and retries on the next tick.

## Build & Run

```bash
# Build from command line
xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Debug build

# Or open in Xcode
open ClaudeUsage.xcodeproj

# Unit tests (builds its own non-hardened copy; see Makefile). The test host
# doesn't poll, so tests never call the API or write the real caches (an
# AppState() in a test does read them).
make test

# Install to /Applications (quit the running copy first)
make install
```

## Data Storage

| What | Where |
|------|-------|
| OAuth token | macOS system keychain (service: `Claude Code-credentials`) |
| Usage cache | `~/Library/Caches/<bundleID>/usage_cache.json` |
| Usage history | `~/Library/Caches/<bundleID>/usage_history.json` |
| Fetch / rate-limit log | `~/Library/Caches/<bundleID>/ratelimit_log.txt` |
| Launch / exit log | `~/Library/Caches/<bundleID>/lifecycle_log.txt` |
| Settings | `UserDefaults.standard` |
| Notification ledger | `UserDefaults.standard`, key `notificationLedger` |
