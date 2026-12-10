# Mistral-hosted activity pricing

Verified **2026-11-11** against Mistral's own documentation and the first-party Vibe CLI **v3.1.0** (`c96a6dbb34d34f8a868b3f67b279ecabbf1aa616`). No account credentials were needed for this research.

## Why Nexus activity was unpriced

Nexus's retained Mistral `usage_log` rows contain prompt/output/cache counters but no positive recorded request cost. Its `model_prices` table contains no Mistral rates. The tracker previously tried exact OpenRouter IDs and a small Claude/OpenAI fallback catalog. Consequently it could count these requests but not value them.

Names alone are insufficient: Mistral hosts third-party DeepSeek and GLM models, and those hosting rates differ from OpenRouter. Pricing must use the recorded **provider as well as model**. Token counters are read from Nexus's database without updating it.

## Verified USD rates per million tokens

| Exact Mistral model IDs | Fresh input | Cached input | Output | Provenance |
| --- | ---: | ---: | ---: | --- |
| `mistral-large-4`, `mistral-large-4-0`, `mistral-large-latest` | 0.70 | 0.07 | 2.10 | [Mistral Large 4 model card](https://docs.mistral.ai/models/mistral-large-4-0.md) |
| `deepseek-v4-1-flash-1017` | 0.30 | 0.007 | 1.20 | [Mistral-hosted DeepSeek model card](https://docs.mistral.ai/models/deepseek-v4-flash-1017.md) |
| `glm-5-2`, `zai-glm-5-2` | 1.40 | 0.14 | 4.40 | [Mistral-hosted GLM 5.2 model card](https://docs.mistral.ai/models/zai-glm-5-2.md); retained for historical activity even though deprecated |
| `glm-5-3`, `zai-glm-5-3`, `zai-glm-5`, `zai-glm-latest` | 1.40 | 0.14 | 4.40 | [Mistral-hosted GLM 5.3 model card](https://docs.mistral.ai/models/zai-glm-5-3.md); the card lists the version and floating aliases |
| `glm-5-3-flash`, `zai-glm-5-3-flash` | 0.15 | 0.03 | 0.50 | [Mistral-hosted GLM 5.3 Flash model card](https://docs.mistral.ai/models/zai-glm-5-3-flash.md); the card lists `zai-glm-5-3-flash` |
| `mistral-vibe-cli-latest` | 1.50 | 0.15 | 7.50 | [Vibe CLI default model configuration](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/core/config/vibe_schema.py), `DEFAULT_ACTIVE_MODEL_CONFIG` |
| `mistral-vibe-cli-fast` | 0.10 | 0.10 | 0.30 | [Vibe CLI utility model configuration](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/core/llm/utility_completion.py), `FAST_MODEL_CANDIDATES`; cache price is unset, so normal input pricing applies |

The `mistral-large-latest` alias was additionally verified against the Large 4 model card on **2026-11-14**; it uses current Large 4 rates, not a historical alias schedule.

The Mistral-hosted model rows are published Mistral API rates; the Vibe aliases are the **CLI's estimates**, not a promise about subscription metering or an invoice. Sources for cache treatment: [Vibe pricing implementation](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/utils/pricing.py) and [configuration reference](https://docs.mistral.ai/vibe/code/cli/configuration-reference.md), `cached_input_price`.

The general API rate list is [Mistral API pricing](https://docs.mistral.ai/inference/pricing.md). The Vibe aliases are not blindly mapped to similarly named public models: for example, the CLI's fast-model estimates differ from the current public Small 4 list rates.

## Calculation and precedence

For Nexus, `prompt_tokens` already includes cache reads and writes. For a supported request with no cache writes:

```
USD = ((prompt_tokens - cache_read_tokens) × fresh_input_rate
       + cache_read_tokens × cached_input_rate
       + completion_tokens × output_rate) / 1,000,000
```

Pi reports fresh input separately; its cache buckets are normalized into the same inclusive-input representation before estimation.

1. Explicit custom rates continue to win.
2. For **Mistral** activity, use the verified exact-model Mistral/CLI rate above when available, before consulting another host's catalog.
3. Other models retain the existing catalog, built-in, and positive recorded-cost fallbacks.

Unknown aliases, batch variants, and unpublished cache-write charges are not guessed. Current list rates/CLI estimates apply to retained history; historical tariff changes are not reconstructed. The UI shows the pricing source and labels all dollar values as estimated API-equivalent value, **not subscription charges**.

Regression coverage in `tests/MistralPricingTests.swift` exercises the real `TokenUsageClient.fetch()` interface: null recorded costs, all five current Nexus model IDs, fresh/cached/output calculations, daily scopes, Pi equivalence, custom overrides, conflicting OpenRouter prices, explicit aliases, and read-only source data.
