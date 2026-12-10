# Antigravity CLI (`agy`) integration

Checked **2026-11-22** against the locally installed Antigravity CLI (`agy`) and local session transcripts. No provider credentials were extracted, logged, or transmitted outside `agy` itself.

## Limits and quota monitoring

- Running `agy -p "/usage" --output-format json` executes the `/usage` slash command non-interactively without creating a conversation or spending model tokens (`"conversation_id": ""`, `"num_turns": 0`, all `usage` counters `0`).
- Child invocations set `AGY_CLI_DISABLE_AUTO_UPDATE=true`, `NO_COLOR=1`, `TERM=dumb`, and `HOME` so passive checks never trigger CLI auto-updates or ANSI formatting.
- Observed response shape:

```json
{
  "conversation_id": "",
  "status": "SUCCESS",
  "command": {
    "name": "usage",
    "data": {
      "groups": [
        {
          "name": "Gemini Models",
          "buckets": [
            {
              "id": "gemini-weekly",
              "name": "Weekly Limit Remaining",
              "window": "weekly",
              "remaining_fraction": 0.9215957522392273,
              "reset_time": "2026-11-28T12:24:04Z"
            },
            {
              "id": "gemini-5h",
              "name": "Five Hour Limit Remaining",
              "window": "5h",
              "remaining_fraction": 0.9588140845298767,
              "reset_time": "2026-11-22T05:16:49Z"
            }
          ]
        }
      ]
    }
  }
}
```

- `remaining_fraction` (`0...1`) is converted to **used** percentage (`(1 - remaining_fraction) * 100`) to match Claude, Codex, and Mistral Vibe across the UI and `--check`.
- Buckets within each group are ordered with `5h` (`5 hours`) before `weekly` (`Weekly`).
- Polling runs every 5 minutes (and on manual Refresh or wake), with a 5-minute backoff after rate-limit errors.

## Activity and transcript schema

- Active conversations write step logs to `~/.gemini/antigravity-cli/brain/<conversation-id>/.system_generated/logs/transcript.jsonl`.
- Companion files such as `transcript_full.jsonl` and `chunks/transcript/*.jsonl` duplicate the same step counters and are excluded.
- Token-bearing rows appear as `"type": "PLANNER_RESPONSE"`, `"status": "DONE"` with top-level `step_index`, `created_at`, `model`, `input_tokens`, `cache_read_tokens`, and `output_tokens`.
- Inspecting consecutive steps confirms `input_tokens` is **uncached** input (for example, step 1 had `input_tokens: 10343, cache_read_tokens: 0, output_tokens: 528` and step 4 had `input_tokens: 3066, cache_read_tokens: 10344`, matching the growing prompt prefix) and `output_tokens` already includes thinking tokens. Therefore `input = input_tokens + cache_read_tokens + cache_creation_tokens` and `total = input + output`.
- Facts are deduplicated per `<conversation-id>:<step_index>` in DuckDB and survive source deletion.

## Model pricing and normalization

- Public CLI models reported by `agy models` append reasoning-effort suffixes (`-low`, `-medium`, `-high`, `-xhigh`) such as `gemini-4-neon-xhigh`, `gemini-4-argon-high`, `gemini-4-hydrogen-low`, `gemini-3.8-flash-medium`, `claude-opus-5-5-high`, `claude-sonnet-5-5-medium`, and `gpt-oss-120b-medium`.
- `PricingCatalog` routes `gemini-*` models to `google/` and falls back to stripping only `-(?:low|medium|high|xhigh)$` after exact and standard-normalized lookups miss. `-max` (e.g., `gpt-5.1-codex-max`), `-pro`, and `:batch` are never stripped.
- OpenRouter catalog IDs verified in `~/.cache/low-signal-usage/openrouter.json` (`USD` / 1M tokens):
  - `google/gemini-4-neon`: `$3.00` input, `$15.00` output, `$0.15` cache read
  - `google/gemini-4-hydrogen`: `$1.50` input, `$7.50` output, `$0.075` cache read
  - `google/gemini-4-argon`: `$2.00` input, `$10.00` output, `$0.10` cache read
  - `google/gemini-3.8-flash`: `$0.825` input, `$4.125` output, `$0.0825` cache read
  - `anthropic/claude-opus-5.5`: `$4.00` input, `$20.00` output, `$0.20` cache read
  - `anthropic/claude-sonnet-5.5`: `$2.00` input, `$10.00` output, `$0.10` cache read
  - `openai/gpt-oss-120b`: `$0.09` input, `$0.36` output
- Offline fallback rates in `TokenUsage.swift` cover `gemini-4-neon`, `gemini-4-hydrogen`, `gemini-3.8-flash`, `claude-opus-5-5`/`5.5`, and `claude-sonnet-5-5`/`5.5`, leaving Gemini cache-write rates unset (`nil`) rather than inventing Anthropic cache-write multipliers.
- Internal aliases (`gemini-pro-orchestrator-neon`, `gemini-pro-orchestrator-g1-pro`, `gemini-flash-worker-agy`) and older transcripts omitting `model` (`Unknown model`) remain unpriced unless configured in `~/.config/low-signal-usage/prices.json`.

## Verification

- `tests/AntigravityTests.swift` exercises binary precedence, non-directory checks, multi-group `/usage` parsing, empty groups, malformed payloads, sanitized auth/exit/timeout errors, rate-limit backoff, `AGY_CLI_DISABLE_AUTO_UPDATE=true`, and real `Process` execution (`UsageAccess.runCommand`).
- `tests/AntigravityActivityTests.swift` exercises transcript discovery, `transcript_full.jsonl` and `chunks/` exclusion, non-planner/non-DONE row filtering, cache-inclusive input normalization, incremental append, partial-line retry, retention after deletion, effort-suffix normalization, offline fallback rates, negative suffix guards, and custom `prices.json` overrides.
