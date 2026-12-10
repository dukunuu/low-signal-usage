# Low Signal Usage

A small native macOS menu-bar app for monitoring Claude, Codex, Mistral Vibe, Antigravity CLI, and OpenCode Go subscription limits and reviewing local AI token activity.

Low Signal Usage has no account service or telemetry. It indexes local token counters in an on-device DuckDB database so subsequent refreshes read only new session lines, then shows the results in a Liquid Glass panel under the notch island or menu-bar icon. Session text is not stored in the index.

> **Status:** Experimental. Claude's and Codex's usage endpoints are not stable public APIs, so upstream changes may require updates.

## Features

- **Notch island**: a Dynamic Island–style shape around the MacBook camera leads with the subscription you used most recently (a window's percentage went up), the fullest one, or one you choose under Settings → Island Shows; it expands on hover into a meter per subscription, and opens the panel on click. Screens without a notch get a compact pill at the top center. Switch back to a menu-bar icon in Settings → Show Usage In.
- **Limits**: usage meters, reset countdowns, provider-reported allowances, and a Claude Code account switcher.
- **Settings** (gear icon, ⌘,): reorder and show or hide the Limits and Activity views and each subscription card. Hiding Activity does not stop local indexing.
- **Multiple subscriptions**: add, rename, remove, show or hide accounts under each subscription in Settings. Switch the displayed account from the name under each card's title; a card's ⋯ menu jumps to its accounts.
- **Claude with no setup**: reads Claude Code’s own sign-in (Keychain on macOS, or `.credentials.json`) without password prompts, with status-line snapshots as a fallback. The official Usage page is always one click away.
- **Banked Claude resets**: see reported counts and expand to check individual expiries.
- **Activity**: weekly or all-time local token totals, daily bars, per-app and per-account totals, and expandable model and pricing details.
- **Local cost estimates** using custom rates, the public OpenRouter model catalog, built-in standard rates, or positive costs recorded by a source app.
- **Liquid Glass** on macOS Tahoe and later: a Control Center–style `NSGlassEffectView` panel with glass reserved for controls and content on quiet platters, light and dark appearances, and an opaque fallback for Reduce Transparency.
- **Incremental local activity index**: after the first import, append-only session logs are read from saved byte cursors; unchanged polls use cached results.
- **Background polling** off the UI thread: Claude, Vibe and OpenCode Go every two minutes, Codex every minute, and Antigravity CLI every five minutes, with refreshes after wake and on demand.
- **Rate-limit backoff** that honors numeric `Retry-After` values and waits at least five minutes after an HTTP 429 response.
- **Privacy-first behavior:** credentials are read locally and sent only to the matching provider's usage endpoint; token counters and file cursors are kept in a local DuckDB index.

## Requirements

- macOS 26 (Tahoe) SDK or newer
- Apple Command Line Tools
- A Claude Code CLI sign-in for live Claude limits (not needed for local Activity)
- A file-backed Codex CLI ChatGPT sign-in for Codex limits
- A Vibe subscription API key saved by the Vibe CLI for Mistral Vibe limits (optional; trackers can be hidden)
- An Antigravity CLI (`agy`) sign-in for Antigravity limits (optional; trackers can be hidden)
- An OpenCode API key saved by Pi (or `OPENCODE_API_KEY`) for OpenCode Go limits (optional; trackers can be hidden)

There is no Xcode project or package manager requirement. On the first build, the script downloads the pinned, checksum-verified DuckDB C library (v1.5.5) from its official release, compiles the Swift sources with `swiftc`, and bundles the native-architecture library in the app. A network connection is needed for this first build; the dependency is cached under `.build/`.

## Install and run

On Apple silicon, download the zip from the [latest release](https://github.com/dukunuu/low-signal-usage/releases/latest), unzip it, and move **Low Signal Usage.app** to Applications. The app is ad-hoc signed, not notarized, so macOS blocks the first launch: open it once, then choose **Open Anyway** in **System Settings → Privacy & Security**. Or clear the download flag with `xattr -dr com.apple.quarantine "/Applications/Low Signal Usage.app"`.

To build from source instead, clone the repository, build the app, and launch it:

```sh
git clone https://github.com/dukunuu/low-signal-usage.git
cd low-signal-usage
./build.sh
open "$HOME/Applications/Low Signal Usage.app"
```

`build.sh` creates `~/Applications/Low Signal Usage.app`, copies the provider icons and DuckDB library, compiles the sources, and ad-hoc signs the resulting app bundle. The app is a menu-bar accessory and does not install a login item. Set `LOW_SIGNAL_APP_PATH` to build a separate bundle elsewhere.

To launch it at login, add `~/Applications/Low Signal Usage.app` under **System Settings → General → Login Items**.

To remove it, quit from the app's ellipsis menu and move the application to the Trash. The local activity index and optional pricing files can be removed separately:

```sh
rm -rf "$HOME/.cache/low-signal-usage" "$HOME/.config/low-signal-usage"
```

## Provider setup

### Claude

Open **Settings** (gear icon), choose **Add Account…** under **Claude Code**, give the profile a name, and enter its Claude Code config folder (the path used for `CLAUDE_CONFIG_DIR`, such as `~/.claude-work`). Each profile has its own limits and local activity. Different logins need different config folders; attribution follows the folder, not the original login that generated a copied session.

The first launch seeds **Personal** from `~/.claude` and imports an existing `~/.claude-team` folder as **Team** for compatibility. After that the saved list is authoritative. You can rename or remove either entry. Removing a profile stops tracking it and hides its history without deleting source files or indexed counters. The switch only hides that profile from **Limits**; it does not affect local Activity.

Each profile uses the sign-in Claude Code saved for that folder, in this order:

1. `.credentials.json` in the profile folder.
2. The login Keychain item Claude Code maintains: `Claude Code-credentials` for `~/.claude`, or `Claude Code-credentials-<first 8 hex digits of SHA-256 of the folder path>` for any other `CLAUDE_CONFIG_DIR`. It is read with `/usr/bin/security`, which Claude Code itself uses to write the item, so its access list already trusts the tool and no Keychain dialog appears. The token stays in memory.
3. A status-line snapshot (below).

The app never refreshes Claude tokens, because rotating them would sign the CLI out. If a token has expired, open Claude Code with that account once and the next refresh picks up the renewed token. The app does not create credential files or copy tokens into its preferences. Without a sign-in, use the card's web arrow or connect the CLI status line:

1. Install `jq` if it isn't available (e.g. `brew install jq`).
2. In the Claude Code card's **…** menu, choose **Copy status-line command**. Set it as the command in [`statusLine` settings](https://code.claude.com/docs/en/statusline#manually-configure-a-status-line) for that config folder. If you already have a custom status line, pipe a copy of the input to the command (e.g. `tee >(/bin/bash '/path/to/claude-statusline.sh') | existing-status-line`) rather than replacing it.
3. Use that account in a Claude Code session. Once Claude reports rate limits to the status line, refresh the app. The hook stores only quota percentages and reset epochs, not credentials or session data. Expired windows are omitted until Claude reports new ones. The snapshot does not include banked resets.

### Codex

Sign in with the Codex CLI using your ChatGPT account:

```sh
codex login
```

The app reads `auth.json` from `CODEX_HOME` (default `~/.codex`). For another account, sign in with a different `CODEX_HOME`, using Codex's file-backed credential store, then add that folder from **Settings → ChatGPT / Codex → Add Account…**. An additional account never falls back to the default credentials.

### Mistral Vibe

Sign in with the Vibe CLI using your Mistral subscription. The app reads `MISTRAL_API_KEY` in this order:

1. The app's environment, when supplied
2. `$VIBE_HOME/.env` (normally `~/.vibe/.env`)
3. The macOS Keychain service `ai.mistral.vibe`, account `MISTRAL_API_KEY` (then legacy service `vibe`)

If necessary, choose **Allow Keychain Access…** in the Vibe card in **Limits**. Background checks never prompt. The app reads literal `.env` values without executing the file and never writes or refreshes credentials. Experimental Vibe OIDC sign-ins and custom/self-hosted endpoints are not supported. Additional Vibe accounts use only `MISTRAL_API_KEY` from the selected `VIBE_HOME` folder’s `.env` file, not the app environment or Keychain.

The tracker displays the **monthly Vibe subscription allowance**, not API spend or local token activity. When Mistral supplies a valid currency, **Limits** shows money used and remaining—for example, **$149.45 left of a $150.00 USD allowance**. This is calculated from the provider's `initial_budget` and `usage_percentage`, not by subtracting local API-value estimates. It represents the included allowance, not the subscription price or an invoice. Remaining allowance stops at zero; usage beyond it is shown separately. Missing/unknown currency leaves the percentage visible without inventing a dollar amount.

Accounts need the `see_org_inference_usage` permission to read the budget. A missing allowance is shown explicitly; API budget values are never substituted. Usage over 100% remains visible, and a pay-as-you-go warning is shown when reported by Mistral. Source details: [`research/mistral-vibe-subscription.md`](research/mistral-vibe-subscription.md).

### Antigravity CLI

Sign in with `agy` in your terminal before opening the app. Rather than reading or duplicating Google OAuth tokens or Keychain entries, the app runs `agy -p "/usage" --output-format json` non-interactively with `AGY_CLI_DISABLE_AUTO_UPDATE=true` (which consumes zero tokens and creates no conversation).

It looks for the `agy` executable in `ANTIGRAVITY_CLI_PATH`, `PATH`, `~/.local/bin/agy`, `~/.local/share/mise/installs/agy/latest/agy`, `~/.local/share/mise/shims/agy`, `~/.antigravity/bin/agy`, `~/.gemini/antigravity-cli/bin/agy`, `/opt/homebrew/bin/agy`, and `/usr/local/bin/agy`. Reported `remaining_fraction` values are converted into **used** percentages for each model group's five-hour and weekly windows. Source details: [`research/antigravity-cli.md`](research/antigravity-cli.md).

For an additional Antigravity account, create a separate home directory, launch the installed `agy` binary with `HOME` set to that folder and `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=true`, and sign in there. Add the same home folder from **Settings → Antigravity CLI → Add Account…**. Additional profiles need a CLI that supports `agy usage --json`; they strip inherited auth environment overrides and use isolated file storage. This does not add Activity sources.

### OpenCode Go

Save an OpenCode API key in [Pi](https://github.com/badlogic/pi-mono) (`/login`, then **OpenCode Go** or **OpenCode Zen**). Pi stores it in `~/.pi/agent/auth.json` (or `$PI_CODING_AGENT_DIR/auth.json`). The app reads the `opencode-go` entry, then `opencode`, then `OPENCODE_API_KEY` if the app's environment has it, then OpenCode's own `auth.json` under `$XDG_DATA_HOME/opencode` or `~/.local/share/opencode`. Keys that Pi resolves by running a shell command (`!…`) are never executed. If a key is rejected (HTTP 401) or has no Go plan (HTTP 403), the next saved key is tried.

The card shows OpenCode Go's rolling **5 hours**, **Weekly**, and **Monthly** windows as percentages with reset times, plus a note when a window reports that it is rate limited. A key with no Go plan, such as a Zen pay-as-you-go key, shows "No OpenCode Go plan" rather than an error. Zen balances are not reported. The endpoint is not a documented public API, and OpenCode does not report dollar amounts, so none are shown.

For another account, add its Pi agent folder (the one containing `auth.json`) under **Settings → OpenCode Go → Add Account…**. Pi's OpenCode Zen/Go activity appears under the Pi card in **Activity**.

## Limits and polling

The limits view calls these provider endpoints directly:

- Claude profiles: `https://api.anthropic.com/api/oauth/usage?cedar_ember=1` (optional reset inventory; falls back to ordinary usage when unsupported)
- Codex: `https://chatgpt.com/backend-api/wham/usage`
- OpenCode Go: `https://opencode.ai/zen/go/v1/usage` (undocumented)
- Mistral Vibe: `https://api.mistral.ai/v1/billing/budget` (`vibe_budget` only)
- Antigravity CLI: local `agy -p "/usage" --output-format json` invocation (no extracted credentials)

Claude and Codex use provider-internal or otherwise undocumented usage endpoints; Vibe uses the billing route used by Mistral's own CLI. A provider can change or throttle these independently of your actual subscription allowance.

The app polls enabled Claude, Vibe and OpenCode Go trackers approximately every 120 seconds, Codex approximately every 60 seconds, and Antigravity CLI approximately every 300 seconds. A manual refresh and a wake event refresh all enabled trackers. When an endpoint returns HTTP 429 (or `agy` reports a rate limit / `RESOURCE_EXHAUSTED`), checks for that endpoint and credential are paused for at least five minutes, or longer when the server supplies a numeric `Retry-After` header. One account's backoff does not block another account; optional-inventory and ordinary-usage requests share backoff for the same credential. The menu-bar exclamation icon means an enabled subscription reported at least 90% usage.

All displayed percentages are **used**, not remaining. Progress bars stop at 100%, but labels preserve over-budget usage. Usage and each reported window's reset countdown are always visible, including ChatGPT / Codex's five-hour and weekly windows; hover a countdown for its local reset date. The overview groups Claude profiles into one card. A failing refresh keeps the last successful in-memory usage visible, labeled **Last reported usage**. Hover the label for the error and timestamp. Unavailable credentials do not show invented zeroes. This does not persist usage across app restarts. ChatGPT / Codex represents Codex's allowance on the ChatGPT plan, not every model's chatgpt.com message limits.

### Banked resets

When Claude reports an eligible inventory, the selected profile shows the number of banked resets. Expand the row for expiry dates, soonest first. Counts include active unused grants even if Claude temporarily gates redemption, and omit paused, spent, future or expired grants. Missing/unsupported inventory is not invented as zero. Reset counts and expiries are display-only, held in memory; raw redemption handles are never retained or logged.

The arrow in the Claude card opens the official Usage page, where you choose and confirm **Reset for free**. Check the browser's account before confirming—it may differ from the tracker you selected. Resets are irreversible, and the app never redeems one automatically. Anthropic currently documents redemption in Claude web/Desktop/Mobile, not Claude Code. Sources and implementation limits: [`research/claude-banked-resets.md`](research/claude-banked-resets.md).

## Activity and local data sources

The Activity tab starts at the current local calendar week. Use the arrows to browse earlier weeks, click a day for its app/model breakdown, or switch to **All time** for all retained local history. Activity shows local token usage and estimated API value only; the current plan allowance and remaining balance are kept in **Limits**. Mistral history from Pi and dugix, and OpenCode Zen/Go history from Pi, remain available here without a duplicate plan card.

The app reads the following local sources:

| Source | Provider/category | Location or selection |
| --- | --- | --- |
| Pi | Codex / Mistral / OpenCode | `~/.pi/agent/sessions`; `openai-codex`, `mistral`, and OpenCode Zen/Go (`opencode`, `opencode-go`, signed in with `OPENCODE_API_KEY`) assistant messages and attributed summaries, attributed by provider |
| Claude Desktop | Claude | `~/Library/Application Support/Claude` JSON conversation records with Anthropic usage fields |
| Claude Code | Claude · profile name | `projects/` inside each configured folder; retained assistant messages and nested subagent logs, scoped by profile |
| Codex CLI/Desktop | Codex | `~/.codex/sessions`, `~/.codex/archived_sessions`, and `~/.codex/state_5.sqlite` as a fallback |
| OpenCode | Codex | OpenAI messages in `~/.local/share/opencode/opencode.db` or legacy `storage/message` JSON |
| dugix | Codex / Mistral | `~/Library/Application Support/dugix/dugix.db` or the XDG data path; `Codex` and `Mistral` backend rows, attributed by provider |
| Antigravity CLI | Antigravity | `~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl`; completed `PLANNER_RESPONSE` token counters (`transcript_full.jsonl` and `chunks/` excluded) |

OpenCode respects `XDG_DATA_HOME` when it is supplied to the app. dugix counters are read from all available local spaces; backends other than Codex and Mistral are excluded. Activity shows **one card per app** (for example, one Pi card and one dugix card), combining provider totals for the selected period. Expand a card for separate provider totals, model breakdowns, pricing sources, and source notes. Underlying counters remain identified by app and provider, so Mistral usage does not inflate Codex totals and matching model names from different providers retain their own pricing. Mistral activity includes all models used through that backend, not just Vibe model aliases, and cannot distinguish subscription-covered requests from API-billed requests.

The selected week/day and **All time** view represent locally indexed history, not a provider billing month or rolling limit window. Web usage and activity from other devices are not included. Once a JSONL session has been indexed, deleting or pruning the source file does not remove its counters. Undated counters appear only in **All time** and are never assigned to an invented date.

The first launch imports retained JSONL history once (which can temporarily use substantial memory on large histories). Upgrading from the Codex-only Pi importer reimports Pi history once to backfill previously skipped Mistral and OpenCode requests; existing Claude and Codex CLI cursors are retained. New Claude profiles import retained `projects/**/*.jsonl` history. Legacy personal facts keep their original account, and deduplication stays scoped to each profile. Later polls check metadata for configured folders, read only appended complete lines, and update the DuckDB index transactionally. Truncated or replaced session files are reconciled; deleted or pruned files keep their indexed facts. Claude Desktop and SQLite-backed sources are refreshed when their files change; they are not tailed byte-by-byte and are not retained after their source records disappear. The `--tokens` diagnostic can use a temporary index if the running app holds the DuckDB writer lock, so that standalone invocation may rescan history.

### Counting and deduplication

- Cached input is included in input totals and is not added a second time.
- Output includes reasoning where the source reports it; reasoning is not added on top of output.
- Streaming snapshots and copied Pi/Claude messages are deduplicated. Pi request IDs are scoped to their provider; Claude Code request IDs are scoped to their account, preventing cross-provider/account collisions.
- Pi reports uncached input separately from cache reads/writes; Dugix already includes cache in its prompt total. Both are normalized to inclusive input without counting cache twice.
- Claude Desktop's Electron Cache and Code Cache are skipped; JSON and small IndexedDB usage records are counted.
- Codex cumulative counters are converted to per-model deltas.
- Sources that record only a total retain an explicitly incomplete input/output split instead of inventing zeroes.
- Other apps' SQLite databases are opened read-only. The app writes only its own activity index at `~/.cache/low-signal-usage/activity.duckdb` (and pricing cache).
- Session text is parsed transiently but not persisted or uploaded. The index stores per-request counters; the UI holds model/day aggregates in memory.

## Cost estimates and model pricing

Displayed dollar values are estimated USD API-equivalent value. They are **not** subscription spend, savings, remaining allowance, or an invoice.

The pricing precedence is:

1. Custom rates in `~/.config/low-signal-usage/prices.json`
2. For known Mistral-hosted models, verified Mistral API rates or first-party Vibe CLI estimates
3. The OpenRouter model catalog
4. Built-in standard rates
5. A positive cost recorded by the source application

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

Mistral activity from dugix and Pi is priced using the recorded provider as well as the model. Verified rates cover Large 4, Mistral-hosted DeepSeek V4.1 Flash 1017, GLM 5.2, GLM 5.3 and GLM 5.3 Flash, and the `mistral-vibe-cli-latest` / `mistral-vibe-cli-fast` aliases. This avoids applying another host's rates to Mistral-served models. Vibe alias values use the first-party CLI's estimates, labeled separately in model pricing. Rates and sources are documented in [`research/mistral-model-pricing.md`](research/mistral-model-pricing.md).

Dugix does not need to record a dollar cost: the tracker calculates fresh-input, cached-input and output value from its retained token counters, without writing back to Dugix's database. Current rates/CLI estimates are applied to history, not historical subscription metering. Unknown models and unpublished cache-write rates remain unavailable unless a custom or positive recorded cost is available. Other Mistral-family model IDs can still resolve to the `mistralai/` OpenRouter catalog namespace.

Claude Fable 5.2 resolves both dash-separated session IDs and dot-separated catalog IDs, with verified offline fallback rates including its discounted cache reads. The `mistral-large-latest` alias uses Mistral's current Large 4 rates. Sources and regression examples: [`research/missing-model-pricing.md`](research/missing-model-pricing.md). `gpt-reserve` remains unavailable without a custom or positive recorded cost because no public API rates were found; a recorded zero is not treated as proof of free usage. Database-only totals without a model or input/output breakdown also remain unpriced.

Cache-write defaults are 1.25× input for five-minute writes and 2× input for one-hour writes when those fields are omitted. Invalid configurations are ignored. Exact model IDs, normalized dated Claude snapshots, and Antigravity reasoning-effort suffixes (`-low`, `-medium`, `-high`, `-xhigh`) are supported; unrelated models, `-max` variants, and batch tiers are not fuzzy-matched. Internal Antigravity aliases (`gemini-pro-orchestrator-*`, `gemini-flash-worker-agy`) and legacy transcripts without a recorded model remain unpriced unless configured in `prices.json`.

## Diagnostics

After building, run a provider check that prints status and usage percentages but never credentials:

```sh
"$HOME/Applications/Low Signal Usage.app/Contents/MacOS/LowSignalUsage" --check
```

`--check` checks every registered provider, including trackers hidden in the UI, without interactive Keychain prompts.

For design work, `--open-panel[=limits|activity|settings]` opens the panel on launch and prints its window number for `screencapture -l`; add `--backdrop` to place a test wallpaper behind it (prints a region for `screencapture -R`, so nothing else on screen is captured) `--light` to force the light appearance, and `--replay-open` to close and reopen the panel over the backdrop for capturing animation frames. `--island-expanded` holds the notch island open.

Run the local token diagnostic to inspect discovered sources and estimates. This may fetch the public pricing catalog if it is not cached, but it does not make provider sign-in requests:

```sh
"$HOME/Applications/Low Signal Usage.app/Contents/MacOS/LowSignalUsage" --tokens
```

If the app reports a stale rate-limit message, remember that the five-minute backoff is held in the running process. Wait for the displayed retry time or quit and relaunch the app. A 429 from a usage endpoint is separate from the percentage reported by the provider.

## Tests

The repository includes provider/credential/polling/HTTP fixtures, parser, aggregation, pricing, and SQLite tests. Provider tests use stubbed HTTP, Keychain and `security` reads, never real credentials:

```sh
mkdir -p .build/tests
for test in UsageTracking KeychainAccess ClaudeSubscription LimitsPresentation Antigravity Dashboard NotchLayout; do
  swiftc -swift-version 5 ClaudeProfile.swift UsageTracking.swift DashboardLayout.swift NotchLayout.swift Providers/*.swift "tests/${test}Tests.swift" \
    -o ".build/tests/$test" -framework Security && ".build/tests/$test" || break
done

DUCKDB="$(./scripts/duckdb-dep.sh)"
for test in TokenUsage ClaudeTeamActivity MistralActivity MistralPricing PricingCoverage ActivityGrouping AntigravityActivity; do
  swiftc ClaudeProfile.swift TokenUsage.swift UsageIndex.swift PricingCatalog.swift ActivityGrouping.swift "tests/${test}Tests.swift" \
    -I "$DUCKDB" -L "$DUCKDB" -lduckdb -Xlinker -rpath -Xlinker "$DUCKDB" \
    -lsqlite3 -o ".build/tests/$test" && env -u XDG_DATA_HOME ".build/tests/$test" || break
done
```

The tests create temporary fixtures and clean them up when they finish.

## Source layout

| File | Purpose |
| --- | --- |
| `main.swift` | App delegate, menu-bar item, refresh coordination, and command-line diagnostics |
| `UsagePanel.swift` | Panel header, glass toolbar, page switcher, inline account controls, and layout editor |
| `NotchLayout.swift` | Notch geometry, the island's headline figure, and the placement setting (no UI, so tests can compile it) |
| `NotchIsland.swift` | The notch island: its always-on-top window, hover tracking, and collapsed and expanded views |
| `GlassPanel.swift` | Borderless `NSGlassEffectView` panel: placement under the menu-bar item and dismissal |
| `DashboardLayout.swift` | Saved navigation and provider-card order and visibility |
| `ClaudeProfile.swift` | Local profile preferences, folder identity, and legacy migration |
| `UsageTracking.swift` | Shared provider interface, registry, scheduling, HTTP/backoff policy, and read-only credential access |
| `Providers/` | Claude, Codex, Mistral Vibe, Antigravity CLI, and OpenCode Go adapters: credentials/CLI discovery, endpoints, response parsing, and tracker metadata |
| `LimitsView.swift` | Provider cards with usage rings, account switcher, and banked resets |
| `ActivityView.swift` | Native local activity presentation, app cards, and provider/model detail |
| `ActivityGrouping.swift` | Combines scoped provider counters into app cards without merging model pricing |
| `TokenUsage.swift` | Local session scanning, aggregation, deduplication, and token breakdowns |
| `UsageIndex.swift` | DuckDB index, versioned file cursors, transactions, and provider-scoped token facts |
| `PricingCatalog.swift` | Model-rate representation, verified Mistral-hosted rates, and OpenRouter/custom pricing |
| `Theme.swift` | System accent colors, platters, glass controls, provider icons, and usage rings |
| `build.sh` | Direct Swift compilation, app-bundle assembly, and ad-hoc signing |
| `tests/` | Provider, token, SQLite, Mistral activity/backfill, and pricing test fixtures |
| `Resources/` | Monochrome Claude, Codex, Mistral, Antigravity and OpenCode marks (the last three from [Lobe Icons](https://github.com/lobehub/lobe-icons), MIT) |

### Adding a tracker

Implement `UsageProvider` in `Providers/` and register it once in `UsageProviders.builtIn`. Each adapter declares a stable ID, display name, icon, accent, polling interval, optional Keychain authorization action, and a `fetch` method returning generic usage windows. The build includes `Providers/*.swift` automatically. Scheduling, tracker preferences, the Limits view, and `--check` consume the registry without provider-specific branches or array positions. Add fixture-based coverage in `tests/UsageTrackingTests.swift`.

## Privacy and security

- No telemetry or account service is included. Local analytical queries run only against the on-device DuckDB index.
- Provider tokens are sent only to their corresponding provider usage endpoint. Authenticated requests never follow redirects.
- The app does not write, rotate, or refresh provider tokens.
- Claude reads only its own Keychain item, through `/usr/bin/security` (trusted by the item's access list, so no dialog), and never uses in-process Keychain reads. For Vibe, background Keychain access suppresses both LAContext UI and legacy login-Keychain dialogs; explicit authorization is available only from the Vibe card. Legacy interaction policy is process-wide, so reads are serialized and restore the previous policy on exit. The deprecated Security policy APIs remain necessary for legacy ACL-protected items.
- The activity index stores local paths, file cursors, request IDs for deduplication, model names, dates, and token/cost counters, but not session text. Indexed JSONL facts survive source-file deletion or pruning. Remove `~/.cache/low-signal-usage/activity.duckdb` to rebuild it from surviving sources.
- OpenRouter pricing is public catalog data and is fetched without credentials or session data.
- The `--check` diagnostic prints usage/error text only.

Review the source and the provider terms before using it with a production account. Claude/Anthropic and Codex/OpenAI are trademarks of their respective owners; this project is independent and is not endorsed by either provider.

## License

No license has been selected for this repository yet. The source is publicly viewable, but unless a license is added, it remains under copyright and should not be redistributed or reused without permission.
