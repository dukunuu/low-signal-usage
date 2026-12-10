# Claude banked resets and the claude-team account

Checked **2026-11-16**. No resets were redeemed, credentials changed, or interactive Keychain requests made during this investigation.

## Provider-documented behavior

Anthropic calls these **limit resets**. Depending on the offer, a reset restores a five-hour allowance, weekly allowance, or Fable allowance. It is not the same as the next scheduled reset, a subscription balance, or usage-credit money. Redemption is irreversible, does not refund billed extra usage, and does not change the normal weekly reset schedule. Expiring offers show their expiry in Settings → Usage. [1]

Anthropic's documented redemption flow is **Settings → Usage → Limit resets → Reset for free → confirmation**, in Claude web, Desktop, or Mobile. The button is not currently available in Claude Code. Restored allowance is shared with Claude Code on the same account. [1]

The app therefore opens `https://claude.ai/settings/usage` rather than implementing an undocumented write operation. The browser can be signed into a different account from the selected tracker; the UI explicitly asks the user to check the account before confirming. Opening this link does not itself spend a reset.

## Read-only inventory: observed integration, not a public API contract

CodexBar's current OAuth integration and fixtures demonstrate an optional `GET https://api.anthropic.com/api/oauth/usage?cedar_ember=1` response containing a `cedar_ember` inventory. That integration uses the existing OAuth bearer credential, `anthropic-beta: oauth-2025-04-20`, and an external-CLI user agent. This is implementation evidence from another client, **not an Anthropic-documented, stable API guarantee**. [2][3]

The observed shape is:

```json
{
  "cedar_ember": {
    "eligible": true,
    "grants": [
      {
        "resets_left": 1,
        "resets_total": 1,
        "paused": false,
        "starts_at": "2026-11-01T00:00:00Z",
        "ends_at": "2026-12-01T00:00:00Z",
        "usable_now": false
      }
    ]
  }
}
```

The count represents active, unexpired, unpaused, unused resets. `usable_now` gates redemption, not whether the reset is banked; Claude's own confirmation flow determines applicability. A reset without a supplied expiry is displayed as **No expiry reported**, not promised to last forever. Expired entries disappear from the displayed inventory even between polls. [2]

Implementation safeguards:

- Unsupported optional inventory requests (HTTP 400/403, excluding a missing `user:profile` scope) retry ordinary usage once. Authentication, scope, rate-limit and server failures are not retried through this fallback. [3]
- Missing, ineligible or malformed inventory never prevents ordinary usage windows from being shown. An explicitly empty eligible inventory is distinct from missing inventory.
- Counts are bounded to 50 resets and 200 grant records; malformed grants are ignored.
- Raw grant identifiers and labels are not retained in snapshots, diagnostics, files, or URL caches. The app retains only expiry dates. These identifiers can be redemption handles, not ordinary display IDs. [2][3]
- Backoff is keyed by endpoint and a one-way credential digest: accounts do not throttle each other, and removing the optional query does not bypass backoff.

## Separate claude-team credentials

Anthropic documents using `CLAUDE_CONFIG_DIR` to keep concurrent Claude accounts separate. On macOS it also scopes the Keychain entry to that directory; fallback `.credentials.json` files live inside that directory. [4]

The local `claude-team` shell setup points at `$HOME/.claude-team`. The app discovers that directory at startup and registers a **Claude Team** tracker with its own stable ID, preference, polling, and explicit Keychain authorization action. Limits presents the two accounts as **Personal** and **Team** tabs in one **Claude Code** card; usage, reset countdowns and individual reset expiries are not collapsed. Connection failures offer an inline authorization action. Failed refreshes retain the last successful in-memory snapshot with an explicit stale timestamp, never copying data between accounts. It does not execute shell aliases, alter either CLI login, or substitute the personal credential if the team credential is missing. Activity additionally imports all retained session/subagent JSONL history from `.claude-team/projects`, alongside `.claude/projects`. Account attribution is stored in the local activity index, retained across daily/weekly scopes and source pruning, and presented as Personal/Team tabs under one Claude Code Activity card. Existing personal facts are migrated in place rather than reimported, preserving history whose source files were already pruned. This attribution is by config directory; it does not reconstruct historical login ownership of copied logs.

The published first-party Claude Code **2.1.74** package's credential-service construction uses `Claude Code-credentials-` plus the first eight hexadecimal characters of SHA-256 of the NFC-normalized custom config-directory path. Default runs without `CLAUDE_CONFIG_DIR` retain the unsuffixed `Claude Code-credentials` service. [5] Metadata-only, noninteractive checks confirmed that both expected entries exist locally; no secret credential fields were printed.

## Verification and limits

`tests/ClaudeSubscriptionTests.swift` exercises discovery, isolated file/Keychain credential routing, explicit authorization scope, inventory expiry/counts, malformed payloads, unsupported-query fallback, sanitized errors, no redemption requests, and account-specific backoff using synthetic fixtures. Existing provider and silent-Keychain tests remain applicable.

A live diagnostic before implementation returned HTTP 429 for the personal Claude usage endpoint, so no immediate retries were made. Live inventory counts are not claimed as verified: the new executable can require fresh, explicit Keychain approval after an ad-hoc rebuild. Unsupported inventory remains visible as not reported, with the official Usage link still available.

## Sources

1. Anthropic, [What is a limit reset?](https://support.claude.com/en/articles/17007452-what-is-a-limit-reset).
2. CodexBar, [ClaudeRateLimitResetCredits.swift](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBarCore/Providers/Claude/ClaudeRateLimitResetCredits.swift).
3. CodexBar, [ClaudeOAuthUsageFetcher.swift](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthUsageFetcher.swift) and [OAuth inventory fixtures/tests](https://github.com/steipete/CodexBar/blob/main/Tests/CodexBarTests/ClaudeOAuthResetCreditsTests.swift).
4. Anthropic, [Authentication: multiple accounts and credential management](https://code.claude.com/docs/en/authentication.md) and [`CLAUDE_CONFIG_DIR`](https://code.claude.com/docs/en/env-vars.md).
5. Anthropic's [published Claude Code 2.1.74 package](https://registry.npmjs.org/@anthropic-ai/claude-code/-/claude-code-2.1.74.tgz), `package/cli.js`, credential-service construction function. The package is used as evidence of the naming algorithm, not vendored into this repository.
