# Missing activity pricing

Verified **2026-11-14** using public primary sources, without account credentials.

## Claude Fable 5.2

Local Claude Code records use `claude-fable-5-2`, while the [OpenRouter models API](https://openrouter.ai/api/v1/models) lists `anthropic/claude-fable-5.2`. The catalog's version-normalization rule included Opus, Sonnet and Haiku but not Fable, so the existing published entry was never selected.

[Anthropic's pricing table](https://platform.claude.com/docs/en/about-claude/pricing.md) and the OpenRouter entry agree on these standard USD rates per million tokens:

| Fresh input | Output | Cache read | 5-minute cache write | 1-hour cache write |
| ---: | ---: | ---: | ---: | ---: |
| 8 | 40 | 0.20 | 10 | 16 |

Fable 5.2's cache-read rate is **0.025× input**, not the older models' 0.1× multiplier. The fix adds Fable to catalog normalization and adds exact dash/dot Fable 5.2 fallback rates for offline use. Dated snapshots normalize through the catalog; unrelated variants and batch IDs are not inferred.

Worked regression fixture: 0.5M fresh input + 1M output + 0.5M cache reads + 0.06M five-minute writes + 0.04M one-hour writes = **$45.34**.

## Mistral Large latest alias

The [Mistral Large 4 model card](https://docs.mistral.ai/models/mistral-large-4-0.md) explicitly lists `mistral-large-4`, `mistral-large-4-0` and `mistral-large-latest` as API names. Its published USD/M rates are **$0.70 fresh input, $0.07 cached input and $2.10 output**. Add the missing floating alias to the existing Mistral-hosted rate lookup, not to a different host's price schedule.

These are current rates applied to retained history, not a reconstruction of earlier alias targets or subscription charges. Cache-write rates remain unpublished and are not invented.

## Deliberately unresolved records

- `gpt-reserve` was absent from the [OpenAI API pricing page](https://developers.openai.com/api/docs/pricing) and the OpenRouter catalog checked above. The inspected local Pi usage records contained only zero recorded cost values, which do not establish that the model is free. Keep its API-equivalent value unavailable unless the user supplies a verified custom rate or the source records a positive cost.
- Codex database-only totals labeled `Unknown model (database total; cache unavailable)` lack both model identity and input/output counters. No model-rate lookup can produce a reliable estimate from these totals alone.

## Regression coverage

`tests/PricingCoverageTests.swift` exercises actual `TokenUsageClient.fetch()` results with offline and cached-catalog fixtures, mixed cache-write durations, daily scopes, normalized Fable IDs, the Mistral floating alias, unavailable reserve pricing, and custom overrides. It makes no provider requests and writes only temporary fixtures.
