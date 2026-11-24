# 7 Day chart: Total / By surface — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a `Total | By surface` toggle to the 7 Day Window card. By surface stacks each surface's share of weekly usage (Claude Code, Chats, Cowork, Claude Duet, Other) over time.

**Architecture:** Decode the API's `seven_day_breakdown` leniently and record each poll's shares on the existing history points (a new optional field, so no migration). A pure `SurfaceStack` helper turns history into bucketed, normalised slices. The 7 Day card renders them as a stacked `AreaMark` chart when the persisted mode is `bySurface`.

**Tech Stack:** Swift 6 / SwiftUI / Swift Charts, macOS 13+, Swift Testing (`import Testing`), `make test`.

**Spec:** `docs/superpowers/specs/2026-11-24-seven-day-by-surface.md`

## Global Constraints

- No new files under `Sources/`. That folder uses explicit `project.pbxproj` file references; put model code in `Sources/Models/UsageData.swift` and view code in `Sources/UI/PopoverView.swift`. New test files under `ClaudeUsageTests/` are fine, because that folder is a synchronized group.
- A malformed or missing `seven_day_breakdown` must never fail decoding of the rest of `UsageResponse`.
- `value(surface) = share / sum(shares) × sevenDayPct`; sum 0 → every value 0.
- Buckets are 30 minutes (`1800` s), aligned to absolute time (`floor(t.timeIntervalSinceReferenceDate / 1800)`), and keep the last point in each bucket.
- Order: `claude_code, chat, cowork, claude_duet, other`, then unknown keys alphabetically.
- Colours: claude_code `.teal`, chat `.blue`, cowork `.purple`, claude_duet `.orange`, other `.gray`; unknown keys cycle `.pink, .indigo, .mint, .brown`.
- Short names: "Code", "Chats", "Cowork", "Duet", "Other"; unknown keys → display name.
- UserDefaults key `sevenDayChartMode`, values `total` | `bySurface`, default `total`.
- Empty-state copy: "Collecting per-surface data. It fills in as the app polls."
- Nothing passed to Swift Charts as an axis value or identity may depend on the clock (`tasks/lessons.md`).
- Commit straight to `main`, with no co-author lines.

## Review Focus

1. **The breakdown disappears after you chose By surface.** Expect the toggle hidden and Total shown, with the saved choice kept → Task 4 test `effectiveMode_fallsBackToTotal_withoutBreakdown`.
2. **A breakdown row with a missing field or a wrong type.** Expect the breakdown to be `nil` and 5h/7d to still decode → Task 1 test `malformedBreakdown_keepsWindows`.
3. **Right after a weekly reset all shares are 0.** Expect zeros, never NaN → Task 3 test `zeroShares_giveZeroValues`.
4. **A new surface key appears ("claude_widget").** Expect it stacked last with a fallback name and colour → Task 3 tests `order_putsUnknownKeysLast_alphabetically`, `displayName_fallsBackToKey`.
5. **History mixes old points (no shares) and new ones.** Expect old points skipped, never drawn as 0 → Task 3 test `pointsWithoutShares_areSkipped`.

---

### Task 1: Decode `seven_day_breakdown` leniently

**Files:**
- Modify: `Sources/Models/UsageData.swift`
- Test: `ClaudeUsageTests/SurfaceUsageTests.swift` (create)

**Interfaces:**
- Produces:
  - `struct SurfaceRow: Codable, Equatable { let key: String; let displayName: String; let percent: Double }` (CodingKeys `key`, `display_name`, `percent`)
  - `struct SevenDayBreakdown: Codable, Equatable { let rows: [SurfaceRow] }`
  - `UsageResponse.sevenDayBreakdown: SevenDayBreakdown?`, declared `var … = nil` so existing memberwise call sites (`DemoData`) still compile. CodingKey `seven_day_breakdown`.
  - `extension UsageResponse { init(from decoder: Decoder) throws }`. It lives in an extension so the memberwise init survives. Windows decode as today; the breakdown is `(try? c.decodeIfPresent(SevenDayBreakdown.self, forKey: .sevenDayBreakdown)) ?? nil`.

- [x] **Step 1: Write the failing tests** in a new `struct BreakdownDecodeTests`. Use the spec's captured JSON trimmed to `five_hour`, `seven_day`, `seven_day_opus: null` and `seven_day_breakdown`, decoded with the same ISO-8601-with-fractional-seconds strategy `APIService` uses (copy that decoder setup into a test helper `func decodeUsage(_ json: String) throws -> UsageResponse`).
  - `liveResponse_decodesRows`: 5 rows; `rows[3] == SurfaceRow(key: "claude_duet", displayName: "Claude Duet", percent: 67)`; `sevenDay?.utilization == 7`.
  - `missingBreakdown_isNil`: JSON without the key → `sevenDayBreakdown == nil`, `fiveHour?.utilization == 2`.
  - `malformedBreakdown_keepsWindows`: `"seven_day_breakdown": {"rows": "oops"}` → breakdown `nil`, `sevenDay?.utilization == 7`. The same holds for a row missing `display_name`.
  - `encodeDecode_roundTrips`: encode a response with a breakdown using `JSONEncoder` (`.iso8601`), decode it again → the breakdown is equal. This is the path `CacheService` takes.
- [x] **Step 2: Run `make test`.** Expected: build fails (`SurfaceRow` undefined).
- [x] **Step 3: Implement the types and `init(from:)`** as in Interfaces.
- [x] **Step 4: Run `make test`.** Expected: all pass, including the existing suites.
- [x] **Step 5: Commit** `Decode the 7-day per-surface breakdown, leniently`.

### Task 2: Record shares on each history point

**Files:**
- Modify: `Sources/Models/UsageData.swift`, `Sources/Services/HistoryService.swift:44-56`
- Test: `ClaudeUsageTests/SurfaceUsageTests.swift`

**Interfaces:**
- Consumes: `UsageResponse.sevenDayBreakdown` (Task 1).
- Produces:
  - `UsageDataPoint.surfaceShares: [String: Double]?`, declared `var … = nil` (synthesized Codable decodes its absence as `nil`).
  - `extension UsageDataPoint { init(response: UsageResponse, at timestamp: Date) }`. It sets all existing fields as `HistoryService.append` does today, plus `surfaceShares` = rows keyed by `key` → `percent`, or `nil` without a breakdown.
  - `HistoryService.append(from:)` builds its point with `UsageDataPoint(response:at: Date())`.

- [x] **Step 1: Write the failing tests** in `struct HistoryShareTests`:
  - `point_fromResponse_carriesShares`: from the Task 1 live JSON → `surfaceShares == ["claude_code": 8, "chat": 13, "cowork": 12, "claude_duet": 67, "other": 0]`, `sevenDayPct == 7`.
  - `point_withoutBreakdown_hasNilShares`.
  - `legacyHistoryJSON_decodes`: `[{"id":"<uuid>","timestamp":"2026-11-20T10:00:00Z","fiveHourPct":3,"sevenDayPct":5}]` decodes with `.iso8601` → one point, `surfaceShares == nil`.
- [x] **Step 2: Run `make test`.** Expected: build fails.
- [x] **Step 3: Implement the field, the init, and switch `append`** to use it.
- [x] **Step 4: Run `make test`.** Expected: all pass.
- [x] **Step 5: Commit** `Log per-surface shares with each history point`.

### Task 3: `SurfaceStack`: order, names, normalised bucketed slices

**Files:**
- Modify: `Sources/Models/UsageData.swift`
- Test: `ClaudeUsageTests/SurfaceUsageTests.swift`

**Interfaces:**
- Consumes: `UsageDataPoint.surfaceShares`, `SevenDayBreakdown` (Tasks 1–2).
- Produces:
  - `struct SurfaceSlice: Identifiable, Equatable { let id: String; let timestamp: Date; let key: String; let value: Double }`. `id` = `"\(bucketIndex)-\(key)"`, where `bucketIndex = Int(floor(timestamp.timeIntervalSinceReferenceDate / 1800))`. `timestamp` is the kept point's own timestamp, so the stack's right edge meets the Total line.
  - `enum SurfaceStack`
    - `static let bucket: TimeInterval = 1800`
    - `static func ordered(_ keys: some Sequence<String>) -> [String]`: deduplicated, known order first, then unknown alphabetically.
    - `static func displayName(for key: String, in breakdown: SevenDayBreakdown?) -> String`: the row's `displayName`, else the key with `_` → space, capitalised.
    - `static func shortName(for key: String, in breakdown: SevenDayBreakdown?) -> String`: the fixed short names, else `displayName`.
    - `static func slices(from points: [UsageDataPoint], since: Date) -> [SurfaceSlice]`: keep points with `timestamp >= since`, non-nil `sevenDayPct` and non-nil `surfaceShares`; keep the last per bucket; emit one slice per key per kept point (keys in `ordered` order across all kept points, missing key → 0) with the normalised value. Output is sorted by timestamp, then key order.
    - `static func legend(_ breakdown: SevenDayBreakdown) -> [SurfaceRow]`: rows with `percent > 0`, in `ordered` order.

- [x] **Step 1: Write the failing tests** in `struct SurfaceStackTests`, using a helper `point(_ t: TimeInterval, pct: Double?, shares: [String: Double]?) -> UsageDataPoint` with timestamps as `Date(timeIntervalSinceReferenceDate: t)`:
  - `liveShares_stackToWeeklyTotal`: one point, pct 7, live shares → values duet ≈ 4.69, chat ≈ 0.91, cowork ≈ 0.84, code ≈ 0.56, other 0 (±0.001); their sum ≈ 7.
  - `sharesOff100_areNormalised`: shares `{chat: 51, cowork: 50}`, pct 10 → the sum is exactly 10 (±1e-9).
  - `zeroShares_giveZeroValues`: all shares 0 → every value is `0`, none NaN.
  - `pointsWithoutShares_areSkipped`: three points, the middle one with `shares: nil` → slices come only from the other two timestamps.
  - `lastPointPerBucket_isKept`: points at t = 1800·10 + 60 and 1800·10 + 900 → only the second timestamp appears.
  - `bucketIDs_dontDependOnSince`: the same points through `since` = t0 and `since` = t0 − 3600 → equal slices.
  - `order_putsUnknownKeysLast_alphabetically`: `ordered(["other","zeta","chat","claude_widget","claude_code"]) == ["claude_code","chat","other","claude_widget","zeta"]`.
  - `displayName_fallsBackToKey`: `displayName(for: "claude_widget", in: nil) == "Claude Widget"`; with the live breakdown, `"chat"` → `"Chats"`.
  - `shortName_usesFixedNames`: `"claude_duet"` → `"Duet"`, `"claude_widget"` → `"Claude Widget"`.
  - `legend_dropsZeroRows_inOrder`: live breakdown → keys `["claude_code","chat","cowork","claude_duet"]`.
- [x] **Step 2: Run `make test`.** Expected: build fails.
- [x] **Step 3: Implement `SurfaceSlice` and `SurfaceStack`.**
- [x] **Step 4: Run `make test`.** Expected: all pass.
- [x] **Step 5: Commit** `Add SurfaceStack to turn history into per-surface slices`.

### Task 4: The toggle and the By surface chart

**Files:**
- Modify: `Sources/Models/AppSettings.swift`, `Sources/UI/PopoverView.swift` (`usageCards`, `UsageCard`, plus a new `SurfaceChartView` in the same file)
- Test: `ClaudeUsageTests/SurfaceUsageTests.swift`

**Interfaces:**
- Consumes: `SurfaceStack.*`, `SurfaceSlice`, `UsageResponse.sevenDayBreakdown`.
- Produces:
  - `enum SevenDayChartMode: String { case total, bySurface }`, with `static func effective(saved: SevenDayChartMode, hasBreakdown: Bool) -> SevenDayChartMode` (`hasBreakdown ? saved : .total`).
  - `AppSettings.sevenDayChartMode: SevenDayChartMode`, `@Published` with a `didSet` that writes `rawValue` under `sevenDayChartMode`. Init reads `SevenDayChartMode(rawValue: defaults.string(forKey:) ?? "") ?? .total`.
  - `extension SurfaceStack { static func colors(for orderedKeys: [String]) -> [String: Color] }` in `PopoverView.swift`.
  - `struct SurfaceChartView: View` with `slices: [SurfaceSlice]`, `breakdown: SevenDayBreakdown?`, `domainStart: Date`, `domainEnd: Date`, `height: CGFloat`.

- [x] **Step 1: Write the failing tests** in `struct ChartModeTests`:
  - `effectiveMode_fallsBackToTotal_withoutBreakdown`: `effective(saved: .bySurface, hasBreakdown: false) == .total`; `(… true) == .bySurface`; `(saved: .total, true) == .total`.
  - `colors_mapKnownAndCycleUnknown`: `colors(for: ["claude_code","claude_duet","a","b","c","d","e"])` → `claude_code: .teal`, `claude_duet: .orange`, `a: .pink`, `e: .pink` (the cycle wraps).
- [x] **Step 2: Run `make test`.** Expected: build fails.
- [x] **Step 3: Add the mode enum and setting** in `AppSettings.swift`.
- [x] **Step 4: Build `SurfaceChartView`.** `AreaMark(x: .value("Time", s.timestamp), y: .value("Usage %", s.value), stacking: .standard)` with `.foregroundStyle(by: .value("Surface", s.key))` and `.interpolationMethod(.catmullRom)`; `chartForegroundStyleScale(domain: orderedKeys, range: orderedKeys.map { colors[$0]! })`; `.chartLegend(.hidden)`. Copy the Total chart's `chartYScale(0...100)`, its y-axis marks, its multi-day x-axis branch, and `chartXScale(domain: domainStart...domainEnd)`. Hover: copy the Total chart's `chartOverlay` pattern, snap to the nearest slice timestamp, draw the dashed `RuleMark`, and annotate it with `"\(Int(total.rounded()))% · " + nonZero.map { "\(shortName) \(String(format: "%.1f", value))" }.joined(separator: " · ")`. Below the chart, add a wrapping legend row from `SurfaceStack.legend(breakdown)`: a 7 pt rounded swatch, then `"\(displayName) \(Int(percent))%"`, `.caption2`, `.secondary`. If there are fewer than 2 distinct slice timestamps, show the empty-state copy instead of the chart, styled like `UsageCard.usageChart`'s empty text.
- [x] **Step 5: Wire up the 7 Day card.** `UsageCard` gains `var surface: (slices: [SurfaceSlice], breakdown: SevenDayBreakdown?)? = nil` and reads `AppSettings` through `@EnvironmentObject`. When `surface != nil && breakdown != nil`, the header shows `Picker("", selection: $settings.sevenDayChartMode) { Text("Total").tag(.total); Text("By surface").tag(.bySurface) }` with `.pickerStyle(.segmented)`, `.labelsHidden()`, `.controlSize(.mini)` and `.fixedSize()`, between the title and the percentage. The body draws `SurfaceChartView` when `SevenDayChartMode.effective(...) == .bySurface`, else today's chart. In `PopoverView.usageCards`, pass `surface: (SurfaceStack.slices(from: state.usageHistory, since: now.addingTimeInterval(-168 * 3600)), response.sevenDayBreakdown)` to the 7 Day card only.
- [x] **Step 6: Run `make test` and `make build`.** Expected: tests pass; build succeeds with no new warnings.
- [x] **Step 7: Commit** `Add Total / By surface toggle to the 7 Day card`.

### Task 5: Demo data, visual check, memory check

**Files:**
- Modify: `Sources/Support/DemoData.swift`
- Test: `ClaudeUsageTests/SurfaceUsageTests.swift`

**Interfaces:**
- Consumes: `SevenDayBreakdown`, `SurfaceRow`, `UsageDataPoint.surfaceShares`.
- Produces: `DemoData.snapshot(for:now:)` responses carry a breakdown, and every history point carries shares.

- [x] **Step 1: Write the failing test** `demoSnapshot_hasBreakdownAndShares` in `struct DemoSurfaceTests`. For each `DemoMode.Scenario.allCases` (add `CaseIterable` if it's missing): the response's breakdown is non-nil; every history point's shares sum to 100; the last point's shares equal the response's rows. Also check that two snapshots with the same `now` produce identical shares (deterministic).
- [x] **Step 2: Run `make test`.** Expected: FAIL (breakdown nil).
- [x] **Step 3: Implement.** Add `shares: [String: Double]` to `Recipe`, using the five keys and summing to 100, with Duet leading in `healthy`, Code in `mixed`, and Cowork in `heavy`. Each history point gets shares from a fixed per-day table: rotate weight between surfaces by `Int(ts.timeIntervalSince(windowStart) / 86400) % n`, then rescale to 100. The final point uses the recipe's shares exactly. No randomness.
- [x] **Step 4: Run `make test`.** Expected: all pass.
- [x] **Step 5: Capture the view for review.** Run `"$APP" --demo mixed --appearance dark --shots <scratchpad> -sevenDayChartMode bySurface`, with `$APP` resolved as in `Scripts/screenshots.sh`. Repeat with `--appearance light`. Expected: the 7 Day card shows the segmented control set to By surface, a stacked chart, a legend, and the countdown. Attach both PNGs to the review.
- [x] **Step 6: Run the memory check** (protocol in `tasks/lessons.md`). Quit the installed app, launch the Debug build with `-sevenDayChartMode bySurface`, open the popover once via System Events, then sample `vmmap --summary <pid>` for the `AttributeGraph` zone's allocation count at 0, 1, 2 and 3 minutes. Expected: flat, within a few hundred allocations, not the tens of thousands per minute of the September leak. Note the CPU % from `ps -o %cpu -p <pid>` while the popover is open. Record the numbers in this plan's Review section.
- [x] **Step 7: Update docs.** In `CLAUDE.md`'s API section, add `seven_day_breakdown` to the response shape and note the Total / By surface toggle under Key Design Decisions (one line each).
- [x] **Step 8: Commit** `Demo data for the per-surface chart; document the breakdown`. Then run `make install`.

---

## Review

**Shipped** on `main`, commits `1d72330..HEAD` (spec/plan, then one commit per task, then the review fixes). Installed to `/Applications`.

- **Tests:** `make test`, 54/54 passing. 23 new tests in `ClaudeUsageTests/SurfaceUsageTests.swift`.
- **Memory** (Debug build, By surface showing, the protocol in `tasks/lessons.md`): AttributeGraph allocations went 18,672 → 18,677 → 18,677 → 18,677 over 3 minutes. CPU was 0.1–0.4% and RSS stayed flat at about 106 MB.
- **Screenshots:** demo `mixed` scenario in dark and light mode, with `-sevenDayChartMode bySurface`. The toggle, stacked layers, wrapping legend and countdown all render correctly.

**Rulings made during the build**
- **Task 3:** two tests compared a set of Doubles with an untyped literal that `#expect` read as whole numbers. I typed the literals explicitly; this changed the tests only.
- **Task 4:** the legend wraps using a small custom `LegendLayout`, because macOS 13 has no built-in flow layout. The hover label hangs off the dashed rule.
- **Task 5:** demo data now uses the API's own display names ("Chats" rather than "Chat").
- **Task 5:** demo mode always quits after capturing, so the memory check ran on the real Debug build. Your history file was temporarily seeded with shares, then the original was restored. The Debug run's ~4 minutes of new points were dropped.
- **Final review:** points whose shares are all 0 while the week has usage are now skipped instead of drawn as 0. The spec is updated to match.

**Final review:** a fresh reviewer on Opus found no Critical or Important issues. Graded by what you'd see, two of its Minor findings were promoted and fixed:
- The hover label now opens away from the nearer edge instead of clipping (`HoverAlignmentTests`).
- Points with an unknown split are skipped (`zeroShares_withUsage_areSkipped`, red then green).

**Deferred minors**
- Slices are computed every second even in Total mode. CPU measured fine.
- An unknown surface's spare colour can change if another unknown key appears or ages out.
- The stacked area smoothly bridges multi-hour gaps in the breakdown.
- `LegendLayout` edge cases: rows measured at a different width, and items wider than the card.
- Not done: the Fable (7 Day) card (out of scope).
