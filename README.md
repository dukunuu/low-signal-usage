# Low Signal Usage

A small native macOS menu-bar app for monitoring Claude and Codex usage limits and reviewing local AI token activity.

Low Signal Usage is intentionally lightweight: it has no third-party dependencies, no account service of its own, no telemetry, and no persistent usage database. It reads the sign-ins and local session files already created by your command-line tools, then shows the results in a native SwiftUI popover.

> **Status:** Experimental. Claude's and Codex's usage endpoints are not stable public APIs, so upstream changes may require updates.

## Features

- **Limits tab** with Claude and Codex rolling-window utilization, progress bars, reset times, and local-time formatting.
- **Activity tab** with weekly or all-time local token totals, input/output breakdowns, cache metrics, daily bars, and expandable app/model detail.
- **Local cost estimates** using custom rates, the public OpenRouter model catalog, built-in standard rates, or positive costs recorded by a source app.
- **Native macOS UI** with semantic AppKit colors, system appearance support, Liquid Glass on macOS Tahoe, and a Ghostty-inspired accent palette.
- **Background polling** off the UI thread: Claude every two minutes and Codex every minute, with refreshes after wake and on demand.
- **Rate-limit backoff** that honors numeric `Retry-After` values and waits at least five minutes after an HTTP 429 response.
- **Privacy-first behavior:** tokens are read locally and sent only to the matching provider's usage endpoint; aggregate counters are held in memory.

## Requirements

- macOS 26 (Tahoe) SDK or newer
- Apple Command Line Tools
- A Claude Code CLI sign-in for Claude limits
- A file-backed Codex CLI ChatGPT sign-in for Codex limits

There is no Xcode project or package manager requirement. The build script compiles the Swift sources directly with `swiftc`. It builds for the architecture of the machine running the script.

## Install and run

Clone the repository, build the app, and launch it:

```sh
git clone https://github.com/dukunuu/low-signal-usage.git
cd low-signal-usage
./build.sh
open "$HOME/Applications/Low Signal Usage.app"
```

`build.sh` creates `~/Applications/Low Signal Usage.app`, copies the provider icons, compiles the sources, and ad-hoc signs the resulting app bundle. The app is a menu-bar accessory and does not install a login item.

To launch it at login, add `~/Applications/Low Signal Usage.app` under **System Settings → General → Login Items**.

To remove it, quit from the app's ellipsis menu and move the application to the Trash. Optional pricing files can be removed separately:

```sh
rm -rf "$HOME/.cache/low-signal-usage" "$HOME/.config/low-signal-usage"
```

## Provider setup

### Claude

Sign in with Claude Code before opening the app:

```sh
claude auth login
```

The app looks for an OAuth access token in this order:

1. `~/.claude/.credentials.json`
2. The macOS Keychain item named `Claude Code-credentials`

If macOS asks for permission, use **Options → Allow Claude Keychain Access…** in the app. Background checks never request Keychain interaction. If the sign-in has expired, sign in again with Claude Code and choose **Refresh**.

### Codex

Sign in with the Codex CLI using your ChatGPT account:

```sh
codex login
```

The app reads the access token from `~/.codex/auth.json`. API-key-only or environment-only authentication is not used for the Codex limits check; a file-backed CLI login is required.

## Limits and polling

The limits view calls these provider endpoints directly:

- Claude: `https://api.anthropic.com/api/oauth/usage`
- Codex: `https://chatgpt.com/backend-api/wham/usage`

These are provider-internal or otherwise undocumented usage endpoints. A provider can change or throttle them independently of your actual subscription allowance.

The app polls Claude approximately every 120 seconds and Codex approximately every 60 seconds. A manual refresh and a wake event refresh both providers. When an endpoint returns HTTP 429, checks for that endpoint are paused for at least five minutes, or longer when the server supplies a numeric `Retry-After` header. The menu-bar exclamation icon means a provider check failed; it does not by itself mean that the account has exhausted its allowance.

All displayed percentages are **used**, not remaining. Supported windows that are absent from a response are omitted. Reset times are displayed in the Mac's local timezone.

## Activity and local data sources

The Activity tab starts at the current local calendar week. Use the arrows to browse earlier weeks, click a day for its app/model breakdown, or switch to **All time** for all retained local history.

The app reads the following local sources:

| Source | Provider/category | Location or selection |
| --- | --- | --- |
| Pi | Codex | `~/.pi/agent/sessions`; only `openai-codex` messages and attributed summaries |
| Claude Code | Claude | `~/.claude/projects`; assistant messages, including subagent logs |
| Codex CLI/Desktop | Codex | `~/.codex/sessions`, `~/.codex/archived_sessions`, and `~/.codex/state_5.sqlite` as a fallback |
| OpenCode | Codex | OpenAI messages in `~/.local/share/opencode/opencode.db` or legacy `storage/message` JSON |
| Nexus Chat | Codex | `~/Library/Application Support/nexus-chat/nexus.db` or the XDG data path; rows whose backend is `Codex` only |

OpenCode respects `XDG_DATA_HOME` when it is supplied to the app. Nexus Chat counters are read from all available local spaces, but other Nexus backends are excluded. Custom session directories are not currently scanned.

The selected week/day and **All time** view represent local retained history, not a provider billing month or rolling limit window. Deleted history, web usage, and activity from other devices are not included. Undated counters appear only in **All time** and are never assigned to an invented date.

### Counting and deduplication

- Cached input is included in input totals and is not added a second time.
- Output includes reasoning where the source reports it; reasoning is not added on top of output.
- Streaming snapshots and copied Pi/Claude messages are deduplicated.
- Codex cumulative counters are converted to per-model deltas.
- Sources that record only a total retain an explicitly incomplete input/output split instead of inventing zeroes.
- SQLite databases are opened read-only.
- Only aggregate counters are retained in memory; session text is not persisted or uploaded.

## Cost estimates and model pricing

Displayed dollar values are estimated USD API-equivalent value. They are **not** subscription spend, savings, remaining allowance, or an invoice.

The pricing precedence is:

1. Custom rates in `~/.config/low-signal-usage/prices.json`
2. The OpenRouter model catalog
3. Built-in standard rates
4. A positive cost recorded by the source application

The app downloads the public OpenRouter model catalog without credentials or session data at most once per day. It caches the response at `~/.cache/low-signal-usage/openrouter.json` and can use cached rates offline. Current rates are applied to historical local requests; historical price schedules are not reconstructed. Unknown rates are shown as unavailable, and `+` indicates a partial estimate or incomplete token breakdown.

Custom rates use USD per million tokens. `input` means uncached input; cache fields are optional:

```json
{
  "your-model-id": {
    "input": 1.0,
    "output": 5.0,
    "cacheRead": 0.1,
    "cacheWrite": 1.25,
    "cacheWrite1h": 2.0
  }
}
```

Cache-write defaults are 1.25× input for five-minute writes and 2× input for one-hour writes when those fields are omitted. Invalid configurations are ignored. Exact model IDs and normalized dated Claude snapshots are supported; unrelated models and batch variants are not fuzzy-matched.

## Diagnostics

After building, run a provider check that prints status and usage percentages but never credentials:

```sh
"$HOME/Applications/Low Signal Usage.app/Contents/MacOS/LowSignalUsage" --check
```

Run the local token diagnostic to inspect discovered sources and estimates. This may fetch the public pricing catalog if it is not cached, but it does not make provider sign-in requests:

```sh
"$HOME/Applications/Low Signal Usage.app/Contents/MacOS/LowSignalUsage" --tokens
```

If the app reports a stale rate-limit message, remember that the five-minute backoff is held in the running process. Wait for the displayed retry time or quit and relaunch the app. A 429 from a usage endpoint is separate from the percentage reported by the provider.

## Tests

The repository includes parser, aggregation, pricing, SQLite, and Ghostty palette tests:

```sh
swiftc TokenUsage.swift PricingCatalog.swift tests/TokenUsageTests.swift \
  -lsqlite3 -o /tmp/usage-token-tests
env -u XDG_DATA_HOME /tmp/usage-token-tests

swiftc GhosttyPalette.swift tests/GhosttyPaletteTests.swift \
  -o /tmp/ghostty-palette-tests
/tmp/ghostty-palette-tests
```

The tests create temporary fixtures and clean them up when they finish.

## Source layout

| File | Purpose |
| --- | --- |
| `main.swift` | App delegate, menu-bar item, provider clients, Keychain access, polling, and command-line diagnostics |
| `ActivityView.swift` | Limits/activity popover and native SwiftUI presentation |
| `TokenUsage.swift` | Local session scanning, aggregation, deduplication, and token breakdowns |
| `PricingCatalog.swift` | Model-rate representation and OpenRouter/custom pricing |
| `GhosttyPalette.swift` | Ghostty configuration and theme resolution |
| `Theme.swift` | Semantic surfaces, typography, and adaptive accent colors |
| `build.sh` | Direct Swift compilation, app-bundle assembly, and ad-hoc signing |
| `tests/` | Token, SQLite, pricing, and palette test fixtures |
| `Resources/` | Monochrome Claude and Codex provider icons |

## Privacy and security

- No telemetry, analytics, or account service is included.
- Provider tokens are sent only to their corresponding provider usage endpoint.
- The app does not write, rotate, or refresh provider tokens.
- Background Keychain access is non-interactive; explicit authorization is initiated only from the app menu.
- Local usage is aggregated in memory and is not stored in a usage database.
- OpenRouter pricing is public catalog data and is fetched without credentials or session data.
- The `--check` diagnostic prints usage/error text only.

Review the source and the provider terms before using it with a production account. Claude/Anthropic and Codex/OpenAI are trademarks of their respective owners; this project is independent and is not endorsed by either provider.

## License

No license has been selected for this repository yet. The source is publicly viewable, but unless a license is added, it remains under copyright and should not be redistributed or reused without permission.
