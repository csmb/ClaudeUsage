# 7 Day chart: Total / By surface

**Status:** shipped · 2026-11-24
**Mockup:** Option 2 in `docs/superpowers/specs/2026-11-24-popover-mockups.html`

## Goal

Let the 7 Day Window card switch between today's single gradient line ("Total")
and a stacked area per surface ("By surface"): Claude Code, Chats, Cowork,
Claude Duet, Other. You can then see *when* each surface used the week, not just
its share now. Everything else in the popover and the menu bar stays as it is.

## What the API gives us

`GET /api/oauth/usage` now returns a `seven_day_breakdown` object alongside the
fields the app already reads. Captured from the live endpoint on 2026-11-24:

```json
"seven_day": { "utilization": 7.0, "resets_at": "2026-11-29T11:59:59.760444+00:00", ... },
"seven_day_breakdown": {
  "as_of": "2026-11-24T22:22:32.792818+00:00",
  "window_started_at": "2026-11-22T11:59:59.760444+00:00",
  "rows": [
    { "key": "claude_code", "display_name": "Claude Code", "percent": 8,  "percent_of_limit": 0 },
    { "key": "chat",        "display_name": "Chats",       "percent": 13, "percent_of_limit": 1 },
    { "key": "cowork",      "display_name": "Cowork",      "percent": 12, "percent_of_limit": 1 },
    { "key": "claude_duet", "display_name": "Claude Duet", "percent": 67, "percent_of_limit": 5 },
    { "key": "other",       "display_name": "Other",       "percent": 0,  "percent_of_limit": 0 }
  ]
}
```

How the numbers relate, checked against that response:

- `window_started_at` is exactly `seven_day.resets_at` minus 7 days. The
  breakdown covers the same quota window as the 7 Day number and resets with it.
- `percent` is each surface's share of this window's usage. The shares sum to 100.
- `percent_of_limit` is that share times the weekly utilization, rounded to a
  whole number: 0 + 1 + 1 + 5 = 7, the weekly 7%. Rounding makes it useless at
  low usage (Claude Code reads 0 here), so the app ignores it and derives the
  same quantity from `percent` and `seven_day.utilization`.
- The API only reports the current split. There is no per-surface history, so
  the app has to record the split on every poll.

The field is undocumented. Its shape may change or it may disappear.

## Behaviour

### Data

- Decode `seven_day_breakdown.rows` into `key`, `display_name`, `percent`.
  Decoding is lenient: if the breakdown is missing or has any other shape, it
  becomes `nil`, and the rest of the response still decodes as today. A bad
  breakdown must never cost the app its 5h/7d numbers.
- Each history point gains an optional `surfaceShares: [key: percent]`, taken
  from the response it was logged from. The field is optional, so
  `usage_history.json` files written by today's build still load (their points
  have no shares), and today's build ignores the new key if you downgrade. No
  migration is needed.
- The cache file keeps the breakdown as part of the stored response, so
  "By surface" survives a relaunch before the first fetch.

### Stacking math

For each history point that has both `sevenDayPct` and `surfaceShares`:

```
value(surface) = share(surface) / sum(all shares) × sevenDayPct
```

Normalising by the sum (not 100) makes the stack's top land exactly on the
Total line, even when the rounded shares add up to 99 or 101. If the shares sum
to 0 while the week's usage is also 0 (right after a weekly reset), every
surface is 0. If the shares sum to 0 but there is usage, the split is unknown,
so that point is skipped like one without shares. Drawing it as 0 would put
the stack under the Total line.

Points without shares (logged before this feature, or while the API omitted the
breakdown) are left out of the stacked chart. During the first week the stack
therefore covers only the recent part of the 7 day axis. The axis itself is
unchanged.

### Downsampling

The popover redraws every second, so the stacked chart draws fewer points than
the Total chart. Points go into **30-minute buckets aligned to absolute clock
time** (not to "now"), and the last point in each bucket is kept. That is at
most 336 points × 5 surfaces. Bucket boundaries and mark identities depend
only on the data, never on the clock. This follows the rule in
`tasks/lessons.md`: anything the once-a-second redraw passes to Swift Charts as
an axis value or identity must not change with the clock.

### Surface order and colour

- Stack order (bottom to top), legend order and colour are fixed per key, so
  the chart never reshuffles: `claude_code`, `chat`, `cowork`, `claude_duet`,
  `other`, then any unknown keys in alphabetical order.
- Colours use system colours, which already adapt to light and dark mode:
  Claude Code `.teal`, Chats `.blue`, Cowork `.purple`, Claude Duet `.orange`,
  Other `.gray`. Unknown keys cycle through `.pink`, `.indigo`, `.mint`, `.brown`.
- Names come from the latest response's `display_name`. A key that's in history
  but no longer in the response falls back to the key with underscores turned
  into spaces and capitalised ("claude_duet" → "Claude Duet").

### UI (7 Day Window card only)

- **Header:** a mini segmented control, `Total | By surface`, sits between the
  card's title and its percentage. It appears only when the current response
  has a breakdown. When it's hidden, the card shows Total whatever the saved
  choice is.
- **Total:** exactly today's chart.
- **By surface:** a stacked `AreaMark` chart with the same frame, height, 0/50/100
  y-axis and date x-axis as Total. Below it is a one-line legend: a colour
  swatch, short name and current share (e.g. "Duet 67%") for each surface
  with a share above 0. The countdown stays where it is.
- **Hover (By surface):** a dashed rule at the nearest bucket and an annotation
  listing that bucket's total and each non-zero surface ("7% · Duet 4.7 · Chats 0.9 …"),
  using the short names below.
- **No data yet:** if By surface is selected but fewer than 2 points have
  shares, the chart area shows "Collecting per-surface data. It fills in as
  the app polls." in the same style as the existing empty-history message.
- **Choice persists** in `UserDefaults` (`sevenDayChartMode`: `total` | `bySurface`),
  and defaults to `total`.

Short names for the legend and the hover annotation: "Code", "Chats", "Cowork", "Duet", "Other".
Unknown keys use their display name.

### Demo mode

`--demo` scenarios include a breakdown and per-point shares, so screenshots
can show the feature. Launching with `-sevenDayChartMode bySurface` opens
the card in By surface mode. Like the other `-key value` pairs that
`Scripts/screenshots.sh` passes, it lands in UserDefaults' argument domain and
is never written to disk, so no new flag is needed. The marketing
screenshots in `screenshots/` stay as they are; the By surface view is
captured once, by hand, for review.

## Out of scope

- The **Fable (7 Day)** card from the `limits[]` array. The Option 2 mockup
  also showed it, but it is a separate change. A follow-up if wanted.
- Usage credits, the menu bar, notifications, `limits[]`, `percent_of_limit`.
- Removing the dead Opus card. It already hides itself because the API sends
  `null`.

## Risks

- **Undocumented field.** Mitigated by lenient decoding and hiding the toggle.
- **Memory growth from Swift Charts** (the cause of the six crashes in
  September). Mitigated by stable bucket identities, and verified with the
  `vmmap` protocol in `tasks/lessons.md` before shipping.
- **CPU per redraw.** Mitigated by downsampling. It's still worth checking
  Activity Monitor while By surface is showing.
