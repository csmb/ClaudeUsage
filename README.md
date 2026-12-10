# ClaudeUsage

A macOS menu bar app that shows your Claude Code usage across rate-limit windows.

## Features

- **Menu bar** — 5h and 7d usage shown inline, each color-coded independently
- **Color coding** — green → yellow → orange → red as utilization climbs
- **Usage cards** — 5-hour window, 7-day window, Opus (when applicable)
- **Countdown timers** — live reset countdown
- **Adaptive polling** — 2 min at critical usage, 5 min at low
- **Offline cache** — shows last-known data with age indicator on open
- **Notifications** — alerts at 75%, 90%, 95% thresholds

## Security

| Property | Value |
|---|---|
| App Sandbox | Disabled (required to read Claude Code's Keychain item) |
| Keychain access | Reads Claude Code's item the way the Claude Code CLI does, via `/usr/bin/security` — no prompts (see `KeychainService.swift` for why) |
| Network | Outbound HTTPS to `api.anthropic.com` only |
| Shell commands | One: `/usr/bin/security find-generic-password`, by absolute path with no shell, to read that item |

## Build & Install

```bash
# Build
xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Debug build

# Install (replace with your DerivedData path)
rm -rf "/Applications/Claude Usage.app"
cp -R ~/Library/Developer/Xcode/DerivedData/ClaudeUsage-*/Build/Products/Debug/"Claude Usage.app" /Applications/
```

Or open in Xcode and press `⌘R`.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Menu bar shows "…" permanently | Open the popover and check the error banner |
| "Item not found" error | Make sure you are logged in to Claude Code (`claude login`) |
| "Rate limited" error | Nothing to do: the app waits for the server's Retry-After (never less than its normal interval, doubling on repeats, up to 30 min) |
| "Sign-in has expired" error | Run `claude` in Terminal; the app picks up the refreshed token on its next poll |
| Menu bar numbers turn grey | No successful update for a while (offline, expired sign-in); open the popover to see why |
| Stale icon in Finder after update | Run `killall Finder && killall Dock` |
